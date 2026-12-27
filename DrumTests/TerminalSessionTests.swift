import AppKit
import SwiftTerm
import Testing
@testable import Drum

@Suite(.serialized) @MainActor
struct TerminalSessionTests {
    @Test func shutdownAfterARealExitDoesNotSignalTheReapedPID() async throws {
        var terminations = 0
        let session = TerminalSession(restartDelay: .seconds(10)) { view, _ in
            view.startProcess(executable: "/bin/sh", args: ["-c", "exit 0"])
        }
        session.terminateProcess = { _ in terminations += 1 }
        session.startIfNeeded()
        let deadline = ContinuousClock().now.advanced(by: .seconds(2))
        while session.isRunning && ContinuousClock().now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!session.isRunning)
        #expect(!session.view.process.running)
        #expect(session.view.process.shellPid != 0, "Pinned SwiftTerm retains the reaped PID")
        session.shutdown()
        #expect(terminations == 0)
    }

    @Test func restartUsesOnlyAnExistingLocalReportedDirectory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var launchedAt: String?
        let session = TerminalSession { _, path in launchedAt = path }
        session.hostCurrentDirectoryUpdate(source: session.view, directory: directory.absoluteString)
        #expect(session.restartDirectory == directory.path)
        session.startIfNeeded()
        #expect(launchedAt == directory.path)
        var local = URLComponents(url: directory, resolvingAgainstBaseURL: false)!
        // Shells report the kernel's host name; Foundation may use another one.
        var name = [UInt8](repeating: 0, count: Int(MAXHOSTNAMELEN))
        #expect(name.withUnsafeMutableBytes { gethostname($0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count) } == 0)
        for host in [String(decoding: name.prefix { $0 != 0 }, as: UTF8.self), ProcessInfo.processInfo.hostName, "LocalHost"] {
            local.host = host
            #expect(TerminalWorkingDirectory.localPath(local.string) == directory.path)
        }
        local.host = "remote.example.invalid"
        session.hostCurrentDirectoryUpdate(source: session.view, directory: local.string)
        #expect(session.restartDirectory == NSHomeDirectory())
        for report in [nil, "https://example.com/tmp", "file:relative", directory.path] as [String?] {
            session.hostCurrentDirectoryUpdate(source: session.view, directory: report)
            #expect(session.restartDirectory == NSHomeDirectory())
        }
        session.hostCurrentDirectoryUpdate(source: session.view, directory: directory.absoluteString)
        try FileManager.default.removeItem(at: directory)
        #expect(session.restartDirectory == NSHomeDirectory())
    }

    @Test func outputQueuedBehindABusyMainThreadStillComesFirst() async throws {
        var launches = 0
        let session = TerminalSession(restartDelay: .milliseconds(20)) { _, _ in launches += 1 }
        defer { session.shutdown() }
        let view = session.view
        view.feed(text: "main screen\u{1B}[?1049h")
        view.dataReceived(slice: Array("full screen".utf8)[...])
        session.processTerminated(source: view, exitCode: 0)
        try await Task.sleep(for: .milliseconds(30))
        // Each time the main thread is busy, the session's next check queues up
        // first and another chunk behind it, long after the previous one.
        for chunk in ["more", "more", "\u{1B}[2J"] {
            let late = Task.detached {
                try? await Task.sleep(for: .milliseconds(120))
                await MainActor.run { view.dataReceived(slice: Array(chunk.utf8)[...]) }
            }
            let busyUntil = ContinuousClock.now + .milliseconds(250)
            while ContinuousClock.now < busyUntil {}
            await late.value
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while launches == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(launches == 1)
        #expect(String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self).contains("main screen"))
    }

    /// Ends the shell, delivers output that was still on its way, and waits
    /// for the exit notice. Returns the screen's text, one string per row.
    private func endShell(_ session: TerminalSession, code: Int32 = 0, late: String = "") async throws -> [String] {
        func notices() -> Int { rows().filter { $0.contains("shell exited") }.count }
        func rows() -> [String] {
            String(decoding: session.view.getTerminal().getBufferAsData(), as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let before = notices()
        session.processTerminated(source: session.view, exitCode: code)
        session.view.feed(text: late)
        let deadline = ContinuousClock.now + .seconds(2)
        while notices() == before, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        return rows()
    }

    @Test func modesLeftByADeadProgramDoNotReachTheNextShell() async throws {
        let session = TerminalSession(restartDelay: .milliseconds(20)) { _, _ in }
        defer { session.shutdown() }
        let view = session.view
        let terminal = view.getTerminal()
        let size = (terminal.cols, terminal.rows)
        view.feed(text: "earlier output\r\n")
        // What a full-screen program switches on, then never switches off:
        // screen, keys, cursor keys, mouse, paste, cursor, line-drawing letters.
        view.feed(text: "\u{1B}[?1049h\u{1B}[>5u\u{1B}[?1h\u{1B}[?1003h\u{1B}[?1006h\u{1B}[?2004h\u{1B}[?25l\u{1B}(0")
        #expect(terminal.isCurrentBufferAlternate && terminal.mouseMode == .anyEvent)
        #expect(terminal.applicationCursor && terminal.bracketedPasteMode)
        #expect(!terminal.keyboardEnhancementFlags.isEmpty && !view.cursorShown)

        // A last clear of its own screen must not reach the main one.
        let rows = try await endShell(session, code: 9, late: "\u{1B}[2J")
        #expect(rows.first == "earlier output" && rows.contains("[shell exited (signal 9)] restarting…"))
        #expect(!terminal.isCurrentBufferAlternate && terminal.mouseMode == .off)
        #expect(!terminal.applicationCursor && !terminal.bracketedPasteMode)
        #expect(terminal.keyboardEnhancementFlags.isEmpty && view.cursorShown)
        #expect((terminal.cols, terminal.rows) == size)
        // Each screen has its own keyboard modes; the other one is clean too.
        view.feed(text: "\u{1B}[?1049h\u{1B}[>8u\u{1B}[?1049l")
        _ = try await endShell(session)
        view.feed(text: "\u{1B}[?1049h")
        #expect(terminal.keyboardEnhancementFlags.isEmpty)
    }

    /// No full-screen program, one using the usual sequence, and one using the
    /// older sequence, which does not save the cursor; at exit or just after.
    @Test(arguments: ["", "\u{1B}[?1049h", "\u{1B}[?1047h"], [false, true])
    func exitNoticeAndPromptGoBelowExistingText(entering: String, late: Bool) async throws {
        let session = TerminalSession(restartDelay: .milliseconds(20)) { view, _ in view.feed(text: "prompt$ ") }
        defer { session.shutdown() }
        session.view.feed(text: "one\r\ntwo\r\nthree\r\nfour" + (late ? "" : entering))
        let rows = try await endShell(session, late: late ? entering : "")
        #expect(Array(rows.prefix(4)) == ["one", "two", "three", "four"])
        let notice = try #require(rows.firstIndex(of: "[shell exited (exit 0)] restarting…"))
        #expect(notice >= 4 && rows[notice + 1] == "prompt$")
    }

    @Test func cutOffSequencesDoNotAnswerForTheDeadProgram() async throws {
        let session = TerminalSession(restartDelay: .milliseconds(20)) { _, _ in }
        defer { session.shutdown() }
        let input = SentKeys()
        session.view.terminalDelegate = input
        session.view.feed(text: "\u{1B}]10;?") // A colour query that never finished.
        #expect(try await endShell(session).contains { $0.contains("shell exited") })
        #expect(!input.text.contains("]10;"))
        session.view.feed(text: "\u{1B}P$q") // A settings query, likewise.
        #expect(try await endShell(session).filter { $0.contains("shell exited") }.count == 2)
        input.bytes = [] // Sent with no process to receive it.
        session.view.feed(text: "\u{1B}P+q544e\u{1B}\\")
        #expect(input.bytes.isEmpty, "The next program's query must not finish the old one")
        // An unfinished image, in a scrolling region it would push text out of.
        session.view.feed(text: "\u{1B}[2J\u{1B}[Hone\r\ntwo\r\nthree\u{1B}[2;3r\u{1B}[3;1H\u{1B}Pq#1!20~")
        #expect(Array(try await endShell(session).prefix(3)) == ["one", "two", "three"])
    }

    @Test func nothingHappensUntilTheOldOutputIsIn() async throws {
        var launches = 0
        let session = TerminalSession(restartDelay: .milliseconds(20)) { _, _ in launches += 1 }
        defer { session.shutdown() }
        let view = session.view
        view.feed(text: "main screen\u{1B}[?1049hfull screen")
        session.processTerminated(source: view, exitCode: 0)
        // A backlog well past the restart delay, and an early power cycle.
        for _ in 0..<12 {
            view.dataReceived(slice: Array("more\r\n".utf8)[...])
            session.startIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            #expect(launches == 0 && view.getTerminal().isCurrentBufferAlternate)
        }
        view.dataReceived(slice: Array("\u{1B}[2J".utf8)[...])
        let deadline = ContinuousClock.now + .seconds(2)
        while launches == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(launches == 1)
        #expect(String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self).contains("main screen"))
    }

    @Test func modesAreClearedEvenWhenTheShellIsNotRestarted() async throws {
        var launches = 0
        let session = TerminalSession(restartDelay: .milliseconds(10)) { _, _ in launches += 1 }
        defer { session.shutdown() }
        // Each exit replaces the restart still pending from the one before.
        for _ in 0..<TerminalSession.maxRestarts { session.processTerminated(source: session.view, exitCode: 0) }
        session.view.feed(text: "\u{1B}[?1049h\u{1B}[?25l")
        let rows = try await endShell(session)
        #expect(rows.contains { $0.contains("not restarting") })
        #expect(launches == 0 && session.launchError == nil)
        #expect(!session.view.getTerminal().isCurrentBufferAlternate && session.view.cursorShown)
    }

    @Test func quitCancelsPendingRestartAndRejectsFurtherLaunches() async throws {
        var attempts = 0
        let session = TerminalSession(restartDelay: .milliseconds(20)) { _, _ in attempts += 1 }
        session.processTerminated(source: session.view, exitCode: 0)
        session.shutdown()
        session.shutdown()
        try await Task.sleep(for: .milliseconds(60))
        session.startIfNeeded()
        session.retryLaunch()
        #expect(attempts == 0)
        #expect(session.isShuttingDown)
        #expect(!session.isRunning)
    }

    @Test func detachAndPowerCyclePreserveTheProcessUntilShutdown() {
        let session = TerminalSession { view, _ in
            view.startProcess(executable: "/bin/sh", args: ["-c", "sleep 30"])
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { session.shutdown(); window.close() }
        let first = TerminalHostView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(first)
        first.attach(session.view)
        let pid = session.view.process.shellPid
        first.setCRTEnabled(false, session: session)
        session.view.removeFromSuperview()
        let second = TerminalHostView(frame: first.frame)
        window.contentView?.addSubview(second)
        second.attach(session.view)
        second.setCRTEnabled(true, session: session)
        #expect(session.view.process.shellPid == pid)
        #expect(session.view.process.running)
        #expect(!session.isShuttingDown)
        session.shutdown()
        #expect(!session.isRunning)
        #expect(!session.view.process.running)
    }

    @Test func failedLaunchRemainsStoppedAndManualRetriesAreBounded() {
        var attempts = 0
        let session = TerminalSession { _, _ in attempts += 1 }
        session.startIfNeeded()
        #expect(!session.isRunning)
        #expect(session.launchError != nil)
        #expect(session.canRetryLaunch)
        session.startIfNeeded()
        #expect(attempts == 1)
        for _ in 0..<10 { session.retryLaunch() }
        #expect(attempts == TerminalSession.maxLaunchFailures)
        #expect(!session.canRetryLaunch)
        #expect(!session.isRunning)
    }

    @Test func manualRetryCanRecoverToAnActualPTY() {
        var attempts = 0
        let session = TerminalSession { view, directory in
            attempts += 1
            if attempts > 1 {
                view.startProcess(executable: "/bin/sh", args: ["-c", "sleep 30"],
                                  currentDirectory: directory)
            }
        }
        defer {
            session.view.processDelegate = nil
            session.view.terminate()
        }
        session.startIfNeeded()
        #expect(!session.isRunning)
        session.retryLaunch()
        #expect(session.isRunning)
        #expect(session.view.process.running)
        #expect(session.launchError == nil)
        #expect(session.launchFailures == 0)
        #expect(!session.canRetryLaunch)
    }
}

@MainActor
private final class SentKeys: NSObject, @MainActor TerminalViewDelegate {
    var bytes: [UInt8] = []
    var text: String { String(decoding: bytes, as: UTF8.self) }
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) { bytes.append(contentsOf: data) }
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}
