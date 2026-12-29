import AppKit
import SwiftTerm
import Synchronization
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

    @Test func aMissingLoginShellStillLeavesAWorkingTerminal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // A folder and a plain text file cannot run either.
        for login in ["/nowhere/bin/fish", directory.path, "/etc/hosts"] {
            let session = TerminalSession(restartDelay: .seconds(60)) { view, path in
                TerminalSession.launchShell(view, directory: path, shell: login)
            }
            defer { session.shutdown() }
            func screen() -> String { String(decoding: session.view.getTerminal().getBufferAsData(), as: UTF8.self) }
            // The new shell copies this at once. It keeps the user's own zsh files out.
            let before = getenv("ZDOTDIR").map { String(cString: $0) }
            setenv("ZDOTDIR", directory.path, 1)
            session.startIfNeeded()
            if let before { setenv("ZDOTDIR", before, 1) } else { unsetenv("ZDOTDIR") }
            #expect(screen().replacingOccurrences(of: "\n", with: "").hasPrefix("[\(login) is not a program that can run; using /bin/zsh]"))
            session.view.send(txt: "echo \"<$SHELL>\"; exit 3\n")
            let deadline = ContinuousClock.now + .seconds(20)
            while session.isRunning || !screen().contains("\n</bin/zsh>"), .now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            #expect(!session.isRunning && screen().contains("\n</bin/zsh>"), "\(screen())")
        }
    }

    @Test func restartUsesOnlyAnExistingLocalReportedDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var launchedAt: String?
        let session = TerminalSession { _, path in launchedAt = path }
        session.hostCurrentDirectoryUpdate(source: session.view, directory: directory.absoluteString)
        #expect(await nextFolder(session) == directory.path)
        session.startIfNeeded()
        try await wait { launchedAt != nil }
        #expect(launchedAt == directory.path)
        var local = URLComponents(url: directory, resolvingAgainstBaseURL: false)!
        // Shells report the kernel's host name; Foundation may use another one.
        var name = [UInt8](repeating: 0, count: Int(MAXHOSTNAMELEN))
        #expect(name.withUnsafeMutableBytes { gethostname($0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count) } == 0)
        for host in [String(decoding: name.prefix { $0 != 0 }, as: UTF8.self), ProcessInfo.processInfo.hostName, "LocalHost"] {
            local.host = host
            #expect(TerminalWorkingDirectory.localPath(local.string) == directory.path)
        }
        for report in ["file://remote.example.invalid/usr", nil, "https://example.com/tmp", "file:relative", "/usr"] as [String?] {
            session.hostCurrentDirectoryUpdate(source: session.view, directory: report)
            #expect(await nextFolder(session) == directory.path, "It says nothing about the local shell")
        }
        try FileManager.default.removeItem(at: directory)
        #expect(await nextFolder(session) == NSHomeDirectory())
        launchedAt = nil
        session.retryLaunch()
        try await wait { launchedAt != nil }
        #expect(launchedAt == NSHomeDirectory(), "Checked again before every launch")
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

    private func nextFolder(_ session: TerminalSession) async -> String {
        await session.restartPath() ?? NSHomeDirectory()
    }

    private func wait(_ location: SourceLocation = #_sourceLocation, until done: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while try await !done() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out", sourceLocation: location)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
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

    @Test func aProgramInFrontOfTheShellIsNoticed() async throws {
        let session = TerminalSession { view, directory in
            view.startProcess(executable: "/bin/zsh", args: ["-f", "-i"], environment: ["TERM=dumb", "PS1=ready "], execName: "-zsh", currentDirectory: directory)
        }
        let view = session.view
        let process = try #require(view.process)
        let foreground = session.foreground
        // An interactive shell ignores a friendly request to end.
        session.terminateProcess = {
            let shell = process.shellPid
            for group in [tcgetpgrp(process.childfd), shell] where group > 0 { kill(-group, SIGKILL) }
            $0.terminate()
            waitpid(shell, nil, 0)
        }
        defer { session.shutdown() }
        func isBusyAfterALook() async throws -> Bool {
            try await Task.sleep(for: .seconds(2))
            return foreground.isBusy
        }
        session.startIfNeeded()
        try await wait { String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self).contains("ready") }
        #expect(try await !isBusyAfterALook())
        view.send(txt: "cat\r")
        try await wait { foreground.isBusy }
        #expect(TerminalForeground.name(of: tcgetpgrp(process.childfd)) == "cat")
        for name in ["tmux", "screen"] {
            foreground.name = { _ in name }
            try await wait { !foreground.isBusy }
            foreground.name = TerminalForeground.name(of:)
            try await wait { foreground.isBusy }
        }
        view.send(txt: "\u{4}")
        try await wait { !foreground.isBusy }
        // One after the other, without a word.
        view.send(txt: "read -t 3 answer; cd /usr/bin; sleep 60\r")
        #expect(try await !isBusyAfterALook())
        #expect(session.subtitle == "~")
        try await wait { foreground.isBusy }
        try await wait { session.subtitle == "/usr/bin" }
        view.send(txt: "\u{3}")
        try await wait { !foreground.isBusy }
        view.send(txt: "exec sh\r")
        #expect(try await !isBusyAfterALook(), "Another shell is not busy")
        view.send(txt: "read -t 3 answer; cd /usr; exec cat\r")
        try await wait { foreground.isBusy }
        try await wait { session.subtitle == "/usr" }
        session.shutdown()
        #expect(!foreground.isBusy, "Or SwiftUI would ask again")
    }

    @Test func resettingTidiesUpWithoutAWordToTheProgram() async throws {
        let session = TerminalSession { view, _ in view.startProcess(executable: "/bin/cat") }
        defer { session.shutdown() }
        let (view, terminal) = (session.view, session.view.getTerminal())
        view.feed(text: "\u{1B}[?1049h")
        session.resetTerminal()
        #expect(terminal.isCurrentBufferAlternate, "Nothing runs, so the last output may still come")
        session.startIfNeeded()
        for mode in [1049, 47] { // The older one does not save the cursor.
            // Full screen, mouse, no cursor, line drawing, a title, and cut off in a question.
            view.feed(text: "\u{1B}[?1049l\u{1B}[2J\u{1B}[H\u{1B}7text\r\n\r\nbelow\u{1B}[2H\u{1B}[?\(mode)h\u{1B}[?1000;1006h\u{1B}[?25l\u{1B}(0\u{1B}]2;Vim\u{7}\u{1B}P$q")
            #expect(terminal.isCurrentBufferAlternate && terminal.mouseMode != .off && !view.cursorShown && session.title == "Vim")
            session.resetTerminal()
            #expect(!terminal.isCurrentBufferAlternate && terminal.mouseMode == .off && view.cursorShown && session.title == "Drum" && !terminal.bracketedPasteMode)
            view.feed(text: "\u{1B}[?1049l") // Later the program ends properly after all.
            // The terminal shows what is typed, and cat repeats it. An answer would come before.
            view.send(txt: "qx\n")
            try await wait { (terminal.buffer.x, terminal.buffer.y) == (0, 5) }
            #expect(screen(session).split(separator: "\n", omittingEmptySubsequences: false).prefix(5).map { $0.trimmingCharacters(in: .whitespaces) } == ["text", "", "below", "qx", "qx"])
        }
        view.feed(text: "\u{1B}[2J\u{1B}[H\u{1B}7text\u{1B}[?47h")
        session.resetTerminal()
        view.feed(text: "x")
        #expect((terminal.buffer.x, terminal.buffer.y) == (1, 1), "Nor over text in the same line")
        // At a prompt, the cursor stays in its place, even right after a full row.
        view.feed(text: "\u{1B}[2J\u{1B}[4Hbelow\u{1B}[H" + String(repeating: "w", count: terminal.cols))
        session.resetTerminal()
        view.feed(text: "x")
        #expect((terminal.buffer.x, terminal.buffer.y) == (1, 1) && terminal.bufferLine(atRow: 1)?.isWrapped == true)
        // Without this, a shell would run each pasted line at once.
        view.feed(text: "\u{1B}[?2004h")
        session.resetTerminal()
        #expect(terminal.bracketedPasteMode)
    }

    /// When it asks for them, and before the next shell starts.
    @Test func aProgramsTitleAndColoursGoWithIt() async throws {
        let session = TerminalSession(restartDelay: .milliseconds(20)) { _, _ in }
        defer { session.shutdown() }
        let view = session.view
        let theme = TerminalTheme(font: .monospacedSystemFont(ofSize: 14, weight: .regular), phosphor: .p3Amber)
        theme.apply(to: view, previous: nil)
        session.appliedTheme = theme
        func colours() -> [NSColor] { [view.nativeForegroundColor, view.nativeBackgroundColor] }
        /// What a program hears about the colour red and the cursor's colour.
        func answers() -> String {
            let (delegate, input) = (view.terminalDelegate, SentKeys())
            view.terminalDelegate = input
            view.feed(text: "\u{1B}]4;1;?\u{7}\u{1B}]12;?\u{7}")
            view.terminalDelegate = delegate
            return input.text
        }
        func picture() throws -> [UInt8] {
            try CapturePixels.rgba(#require(TerminalBitmapStore().capture(view, scale: 1, liveResize: false)))
        }
        view.feed(text: "text")
        let (own, ownAnswers, ownPicture) = (colours(), answers(), try picture())
        #expect(ownAnswers.contains("]4;1;") && ownAnswers.contains("]12;"))
        view.feed(text: "\u{1B}]10;#00f;#0f0\u{7}")
        let its = colours()
        #expect(zip(own, its).allSatisfy { $0 != $1 })
        #expect(try picture() != ownPicture)
        view.feed(text: "\u{1B}]110\u{7}")
        #expect(colours() == [own[0], its[1]])
        view.feed(text: "\u{1B}]111\u{1B}\\")
        #expect(colours() == own)
        #expect(try picture() == ownPicture)
        view.feed(text: "\u{1B}]4;1;#0ff\u{7}")
        let changed = answers()
        view.feed(text: "\u{1B}]110\u{7}\u{1B}]111\u{7}")
        #expect(changed != ownAnswers && answers() == changed, "These two were the theme's already")
        // Now it dies, with the same title put aside many times.
        view.feed(text: "\u{1B}]10;#00f;#0f0;#f0f\u{7}\u{1B}]4;1;#0ff\u{7}\u{1B}]2;a server\u{7}")
        view.feed(text: String(repeating: "\u{1B}[22;0t", count: 50) + "\u{1B}]2;a program\u{7}")
        #expect(colours() == its && answers() != ownAnswers && session.title == "a program")
        _ = try await endShell(session)
        #expect(colours() == own && answers() == ownAnswers && session.title == "Drum")
        view.feed(text: "\u{1B}[23;0t")
        #expect(session.title == "Drum")
        view.feed(text: "\u{1B}]4;1;#0ff\u{7}")
        _ = try await endShell(session)
        #expect(answers() == ownAnswers, "Also if it left the other colours alone")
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

    @Test func optionTypesTheLayoutsCharactersOnlyWhenItIsNotMeta() throws {
        let suite = "drum.option.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.terminal.shutdown() // No shell: the keys go to a recorder.
        let view = state.terminal.view
        let input = SentKeys()
        view.terminalDelegate = input
        var monitor: (NSEvent.EventTypeMask, (NSEvent) -> NSEvent?)?
        view.addKeyMonitor = { monitor = ($0, $1); return nil }
        view.isTakenByMenu = { _ in false }
        view.typedWithoutControl = { _ in "[" }
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeFirstResponder(view)
        defer { window.contentView = nil; window.close() }
        /// Sends one key event the way AppKit does: to the monitor the view
        /// registered, then what that passes on to the window, first as a shortcut.
        func press(_ key: String, typing character: String? = nil, _ keyCode: UInt16, with modifiers: NSEvent.ModifierFlags = .option,
                   _ type: NSEvent.EventType = .keyDown, repeating: Bool = false) throws -> String {
            input.bytes = []
            let event = try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: character ?? key,
                charactersIgnoringModifiers: key, isARepeat: repeating, keyCode: keyCode))
            let (mask, handler) = try #require(monitor)
            #expect(mask.contains(NSEvent.EventTypeMask(type: type)))
            let passedOn = try #require(handler(event))
            #expect(passedOn === event, "Keys go on unchanged")
            if type != .keyDown || !window.performKeyEquivalent(with: passedOn) { window.sendEvent(passedOn) }
            return input.text
        }
        /// Arrows, Delete, Return and Escape.
        func pressKeysThatTypeNothing() throws -> [String] {
            [try press("\u{F702}", 123), try press("\u{F703}", 124), try press("\u{7F}", 51), try press("\r", 36), try press("\u{1B}", 53)]
        }
        /// A German layout puts [ on Option-5.
        func pressControlBracket() throws -> String { try press("5", typing: "\u{1B}", 23, with: [.control, .option]) }
        #expect(state.optionAsMeta, "Meta stays the default")
        for keyboard in ["ordinary", "kitty"] {
            if keyboard == "kitty" { view.feed(text: "\u{1B}[>3u") }
            state.optionAsMeta = true
            // A German layout puts @ on Option-L.
            let meta = try press("l", typing: "@", 37)
            #expect(meta == (keyboard == "kitty" ? "\u{1B}[108;3u" : "\u{1B}l"))
            let others = try pressKeysThatTypeNothing()
            #expect(!others.contains(""))
            let controlFive = try pressControlBracket()
            #expect(controlFive == (keyboard == "kitty" ? "\u{1B}[53;7u" : "\u{1B}5"))
            _ = try press("o", 31, with: [.control, .option, .command])
            #expect(try press("l", typing: "@", 37) == meta, "SwiftTerm's hidden shortcut changes nothing")
            state.optionAsMeta = false
            #expect(try press("l", typing: "@", 37) == "@")
            #expect(try pressKeysThatTypeNothing() == others, "\(keyboard): moving and deleting by word still work")
            #expect(try pressControlBracket() == (keyboard == "kitty" ? controlFive : "\u{1B}"))
            #expect(try press("l", typing: "@", 37) == "@", "Each key decides for itself")
        }
        // A release matches its press after another key, and after Control is
        // let go first, even if the key repeats in between.
        #expect(try press("\u{F702}", 123, .keyUp) == "\u{1B}[1;3:3D")
        _ = try press("5", typing: "[", 23, repeating: true)
        #expect(try press("5", typing: "[", 23, .keyUp) == "\u{1B}[53;3:3u")
        state.optionAsMeta = true
        #expect(try press("l", typing: "@", 37, .keyUp).isEmpty, "It was typed, and typed characters have none")
        state.optionAsMeta = false
        let relaunched = AppState(defaults: defaults)
        defer { relaunched.terminal.shutdown() }
        #expect(!relaunched.optionAsMeta && !relaunched.terminal.view.optionAsMetaKey)
    }

    /// SwiftTerm has a hidden shortcut for this. As a menu item it cannot get
    /// out of step with the setting.
    @Test func optionAsMetaShortcutIsAMenuItem() {
        let items = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
        #expect(items.filter { $0.keyEquivalent == "o" && $0.keyEquivalentModifierMask == [.option, .command] }.map(\.title)
                == ["Use Option as Meta Key"])
    }

    /// The shell reports nothing at all, or one folder before it moves to another.
    @Test(arguments: ["", "printf '\\033]7;file:///usr\\007'; "])
    func restartFollowsAShellThatMovesSilently(after report: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drum cwd \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var launches: [String] = []
        let session = TerminalSession(restartDelay: .milliseconds(20)) { view, directory in
            launches.append(directory)
            guard launches.count == 1 else { return }
            // A real shell on a real PTY. It exits once it is sent a line.
            view.startProcess(executable: "/bin/sh", args: ["-c", "\(report)cd '\(folder.path)'; printf moved; read line"])
        }
        defer { session.shutdown() }
        session.startIfNeeded()
        let pid = session.view.process.shellPid
        // The system spells out symbolic links, such as /var in the path to this folder.
        let expected = try #require(realpath(folder.path, nil).map { String(cString: $0) })
        try await wait { await nextFolder(session) == expected }
        #expect(TerminalFolder(of: pid)?.path == expected)
        session.view.send(txt: "\n")
        try await wait { launches.count == 2 }
        #expect(launches.count == 2 && launches.last == expected)
        #expect(TerminalFolder(of: pid) == nil, "Gone with the process")
    }

    @Test func aFolderIsOnlyUsedWhileItIsTheSameOne() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (old, moved) = (base.appendingPathComponent("old"), base.appendingPathComponent("moved"))
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: base) }
        let shell = Process(), input = Pipe()
        (shell.executableURL, shell.currentDirectoryURL, shell.standardInput) = (URL(fileURLWithPath: "/bin/cat"), old, input)
        try shell.run()
        defer { try? input.fileHandleForWriting.close() }
        let seen = try #require(TerminalFolder(of: shell.processIdentifier))
        #expect(seen.usablePath == seen.path && seen.path.hasSuffix("/old"))
        // Renamed, and now another folder has its old name.
        try files.moveItem(at: old, to: moved)
        #expect(seen.usablePath == nil)
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        #expect(seen.usablePath == nil)
        let again = try #require(TerminalFolder(of: shell.processIdentifier))
        #expect(again.path.hasSuffix("/moved") && again.usablePath == again.path, "The shell is still in it")
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: moved.path)
        #expect(again.usablePath == nil, "It exists, but nobody can enter it")
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: moved.path)
        for (report, path) in [(old.path, old.path), ("/etc/hosts", nil), ("/nowhere", nil)] as [(String, String?)] {
            #expect(TerminalFolder(reported: report).usablePath == path)
        }
    }

    @Test(.timeLimit(.minutes(1))) func theNewestAnswerOrReportCounts() async throws {
        let answers = DispatchSemaphore(value: 0)
        let (asked, ask) = AsyncStream.makeStream(of: Void.self)
        var looks = asked.makeAsyncIterator()
        let session = TerminalSession { view, _ in view.startProcess(executable: "/bin/cat") }
        defer {
            session.shutdown()
            for _ in 0..<9 { answers.signal() }
        }
        func output(_ text: String) { session.view.dataReceived(slice: Array(text.utf8)[...]) }
        session.startIfNeeded()
        session.patience = .seconds(60)
        session.findFolder = { _ in ask.yield(); answers.wait(); return TerminalFolder(reported: "/bin") }
        output("x")
        await looks.next(isolation: #isolation)
        // The shell reports a folder while the system has not answered yet.
        output("\u{1B}]7;file:///usr\u{7}")
        answers.signal()
        // That output leads to another look, and there is only one at a time.
        await looks.next(isolation: #isolation)
        #expect(await nextFolder(session) == "/usr", "The answer is older than the report")
        // A remote report does not make the answer any older.
        output("\u{1B}]7;file://elsewhere.example.invalid/usr\u{7}")
        answers.signal()
        await looks.next(isolation: #isolation)
        #expect(await nextFolder(session) == "/bin", "The system has seen the shell since")
    }

    @Test(.timeLimit(.minutes(1))) func lateOutputDoesNotReachTheNextShell() async throws {
        let answers = DispatchSemaphore(value: 0)
        let (asked, ask) = AsyncStream.makeStream(of: String.self)
        var questions = asked.makeAsyncIterator()
        var launches: [(path: String, isAlternate: Bool, pastes: Bool)] = []
        let session = TerminalSession(restartDelay: .milliseconds(20)) { view, path in
            launches.append((path, view.getTerminal().isCurrentBufferAlternate, view.getTerminal().bracketedPasteMode))
        }
        defer {
            session.shutdown()
            for _ in 0..<9 { answers.signal() }
        }
        session.patience = .seconds(60)
        session.findPath = { ask.yield($0.path); answers.wait(); return $0.usablePath }
        session.hostCurrentDirectoryUpdate(source: session.view, directory: "file:///bin")
        session.processTerminated(source: session.view, exitCode: 0)
        // The file system takes its time, and the old shell's last output comes.
        #expect(await questions.next(isolation: #isolation) == "/bin")
        session.view.dataReceived(slice: Array("\u{1B}]7;file:///usr\u{7}\u{1B}[?1049h\u{1B}[?2004h".utf8)[...])
        answers.signal()
        #expect(await questions.next(isolation: #isolation) == "/usr")
        #expect(launches.isEmpty)
        answers.signal()
        try await wait { !launches.isEmpty }
        let launch = try #require(launches.first)
        #expect(launch.path == "/usr" && !launch.isAlternate && !launch.pastes)
        // That launch failed, so a second exit does not start another shell, nor look for a folder.
        #expect(session.launchError != nil)
        session.findPath = { _ in Issue.record("Asked for a folder"); return nil }
        session.processTerminated(source: session.view, exitCode: 0)
        try await wait { (screen(session).components(separatedBy: "shell exited").count - 1) == 2 }
        #expect(launches.count == 1)
    }

    @Test func theSubtitleIsWhereTheShellStarts() async throws {
        var launches = 0
        let session = TerminalSession { view, _ in
            launches += 1
            view.startProcess(executable: "/bin/cat")
        }
        defer { session.shutdown() }
        #expect(session.subtitle == "~")
        let changes = Mutex(0)
        withObservationTracking { _ = session.subtitle } onChange: { changes.withLock { $0 += 1 } }
        session.hostCurrentDirectoryUpdate(source: session.view, directory: "file:///nowhere")
        #expect(session.subtitle == "/nowhere" && changes.withLock { $0 } == 1)
        session.startIfNeeded()
        try await wait { launches == 1 }
        #expect(session.subtitle == "~", "It cannot start in the last folder, and has printed nothing yet")
    }

    @Test func longFolderNamesKeepTheirEnd() {
        let home = NSHomeDirectory()
        func name(_ path: String) -> String { TerminalFolder(reported: path).name }
        #expect(name(home) == "~" && name(home + "/a folder") == "~/a folder" && !name(home + "2").hasPrefix("~") && name("/") == "/")
        let longest = "/" + String(repeating: "x", count: TerminalFolder.longestName - 1)
        #expect(name(longest) == longest && name("/usr" + longest) == "…" + longest)
        // What the system gives of a path with such names could be few characters.
        let family = "/" + String(repeating: "👨‍👩‍👧‍👦", count: 9)
        #expect(name(family).unicodeScalars.first == "…" && name(family).hasSuffix("👨‍👩‍👧‍👦"))
    }

    /// A question to a dead volume keeps a thread, so there is none without need.
    @Test(.timeLimit(.minutes(1))) func noFolderIsLookedForWithoutAShellToStart() async throws {
        let questions = Mutex(0)
        let session = TerminalSession(restartDelay: .milliseconds(20)) { _, _ in }
        defer { session.shutdown() }
        session.findPath = { _ in questions.withLock { $0 += 1 }; return nil }
        session.hostCurrentDirectoryUpdate(source: session.view, directory: "file:///bin")
        for _ in 0...TerminalSession.maxRestarts { session.processTerminated(source: session.view, exitCode: 0) }
        try await wait { screen(session).contains("not restarting") }
        #expect(questions.withLock { $0 } == 0)
        let quitting = TerminalSession(restartDelay: .milliseconds(20)) { _, _ in }
        quitting.findPath = session.findPath
        quitting.hostCurrentDirectoryUpdate(source: quitting.view, directory: "file:///bin")
        quitting.processTerminated(source: quitting.view, exitCode: 0)
        quitting.shutdown()
        try await Task.sleep(for: .milliseconds(300))
        #expect(questions.withLock { $0 } == 0)
    }

    private func screen(_ session: TerminalSession) -> String {
        String(decoding: session.view.getTerminal().getBufferAsData(), as: UTF8.self)
    }

    @Test(.timeLimit(.minutes(1))) func anOverlongPathIsNotTakenForAnotherFolder() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("drum-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let shell = Process(), input = Pipe(), output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.currentDirectoryURL = base
        shell.arguments = ["-c", """
            echo ready; read line
            d=$(printf 'd%.0s' $(seq 100)); for i in $(seq 12); do mkdir $d; cd $d; done
            echo deep; read line
            cd '\(base.path)'; rm -rf '\(base.path)'
            """]
        (shell.standardInput, shell.standardOutput) = (input, output)
        try shell.run()
        var lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
        let ready = try await lines.next(isolation: #isolation)
        let start = try #require(TerminalFolder(of: shell.processIdentifier))
        #expect(ready == "ready" && start.usablePath?.hasSuffix(base.lastPathComponent) == true)
        input.fileHandleForWriting.write(Data("\n".utf8))
        let deep = try await lines.next(isolation: #isolation)
        // The system gives only the end of a path this long: "/ddd…" is not it.
        let end = try #require(TerminalFolder(of: shell.processIdentifier), "Not even the folder before is it")
        #expect(deep == "deep" && end != start && end.usablePath == nil)
        #expect(end.name == "…" + end.path.suffix(TerminalFolder.longestName))
        #expect(shell.isRunning)
        try input.fileHandleForWriting.close()
        while shell.isRunning { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test(.timeLimit(.minutes(1))) func aDeadVolumeKeepsAFewThreadsAtMost() async throws {
        let stuck = DispatchSemaphore(value: 0)
        for _ in 0..<TerminalWorkingDirectory.mostWaiting {
            #expect(await TerminalWorkingDirectory.answer(within: .milliseconds(10)) { stuck.wait(); return true } == nil)
        }
        #expect(await TerminalWorkingDirectory.answer { true } == nil, "It does not even ask")
        for _ in 0..<TerminalWorkingDirectory.mostWaiting { stuck.signal() }
        try await wait { await TerminalWorkingDirectory.answer { true } == true }
    }

    @Test func selectedTextSurvivesOutputButNeverMovesToOtherText() throws {
        let session = TerminalSession { _, _ in }
        defer { session.shutdown() }
        let view = session.view
        let terminal = view.getTerminal()
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        /// Selects the word "keep" wherever it is.
        func select() throws {
            let row = try #require((0..<600).last {
                terminal.bufferLine(atRow: $0)?.translateToString(trimRight: true).hasPrefix("keep") == true
            })
            view.selection.setSelection(start: Position(col: 0, row: row), end: Position(col: 4, row: row))
            #expect(view.selection.getSelectedText() == "keep")
        }
        output("first\r\nkeep this\r\n")
        try select()
        output("\rworking /")
        output("\rworking -\r\nmore\r\n")
        #expect(view.selection.active && view.selection.getSelectedText() == "keep")
        // It follows its line up into the scrollback, and goes when the line does.
        var kept = 0
        while view.selection.active, kept < 1_000 {
            #expect(view.selection.getSelectedText() == "keep")
            output("line \(kept)\r\n")
            kept += 1
        }
        #expect((490..<530).contains(kept), "\(kept)")
        // Clearing the history, a reset, or another screen would leave it on other text.
        for change in ["\u{1B}[3J", "\u{1B}c", "\u{1B}[?1049h"] {
            output(String(repeating: "filler\r\n", count: 40) + "keep this\r\n" + String(repeating: "filler\r\n", count: 40))
            try select()
            output("\(change)text")
            #expect(!view.selection.active, "\(change.debugDescription)")
            output("\u{1B}[?1049l")
        }
        // One chunk can move the selection and then put its own lines back there.
        let rows = terminal.rows
        output("\u{1B}c" + (0..<rows * 2).map { "row \($0)" }.joined(separator: "\r\n"))
        view.selection.setSelection(start: Position(col: 0, row: rows), end: Position(col: 5, row: rows))
        output("\u{1B}[3J" + String(repeating: "\r\n", count: 501) + "other\u{1B}[3J")
        #expect(view.getSelection() == nil)
        output("\u{1B}c1\r\n2\r\nA\r\nB\r\nC\r\nD\r\n")
        view.selection.setSelection(start: Position(col: 0, row: 2), end: Position(col: 1, row: 5))
        output("\u{1B}[1;2r\u{1B}[2;1H\n\n\n\u{1B}[4;5r\u{1B}[4;1H\u{1B}[1LX\u{1B}[3J")
        #expect(view.getSelection() == nil)
        // Asking for the screen that is already there changes nothing.
        output("\u{1B}c" + String(repeating: "filler\r\n", count: 40) + "keep this\r\n")
        try select()
        output("\u{1B}[?47l\u{1B}[?1047l")
        #expect(view.selection.active)
        // Select All means what was there, not what comes later.
        output("last line")
        view.selectAll()
        let all = try #require(view.getSelection())
        view.feed(text: "\r\n[Drum's own notice]\r\n")
        output("later\r\nlater\r\n")
        #expect(view.getSelection() == all && all.hasSuffix("keep this\nlast line"))
        // Drum itself leaves the alternate screen when a program died in it.
        output("\u{1B}[?1049hkeep this")
        try select()
        view.feed(text: "\u{1B}[?1049l")
        #expect(!view.selection.active)
    }

    /// Without Shift the mouse belongs to a program that asks for it.
    @Test func textSelectedWithShiftOutlastsOutputOfAProgramThatReadsTheMouse() throws {
        let session = TerminalSession { _, _ in }
        let view = session.view
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        let input = SentKeys()
        view.terminalDelegate = input
        defer { session.shutdown(); window.contentView = nil; window.close() }
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        let cell = NSSize(width: view.getOptimalFrameSize().width / CGFloat(view.getTerminal().cols), height: view.rowHeight)
        func mouse(_ type: NSEvent.EventType, column: Int, with modifiers: NSEvent.ModifierFlags = []) throws {
            let point = NSPoint(x: (CGFloat(column) + 0.5) * cell.width, y: view.bounds.height - cell.height / 2)
            let event = try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: modifiers, timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            default: view.mouseUp(with: event)
            }
        }
        func drag(with modifiers: NSEvent.ModifierFlags) throws {
            try mouse(.leftMouseDown, column: 0, with: modifiers)
            for column in 0...4 { try mouse(.leftMouseDragged, column: column, with: modifiers) }
            try mouse(.leftMouseUp, column: 4, with: modifiers)
        }
        output("\u{1B}[2J\u{1B}[Hkeep this\r\n\u{1B}[?1002h\u{1B}[?1006h")
        try drag(with: .shift)
        output("drawing\r\nand drawing")
        #expect(view.keeper.text?.hasPrefix("keep") == true)
        try mouse(.leftMouseDown, column: 8, with: .shift)
        #expect(view.keeper.text?.hasPrefix("keep thi") == true, "Shift extends it")
        #expect(input.bytes.isEmpty)
        try mouse(.leftMouseDown, column: 6)
        #expect(!view.selection.active && input.text == "\u{1B}[<0;7;1M", "The program gets this click, and the selection is over")
        output("more")
        input.bytes = []
        try drag(with: [])
        #expect(!view.selection.active && input.text == "\u{1B}[<0;1;1M" + (1...5).map { "\u{1B}[<32;\($0);1M" }.joined() + "\u{1B}[<0;5;1m")
        output("\u{1B}[>1s")
        view.selectAll()
        input.bytes = []
        try drag(with: .shift)
        #expect(!view.selection.active && input.text.hasPrefix("\u{1B}[<4;1;1M"), "It wants Shift for itself")
    }

    @Test func copyTakesWhatWasSelectedAndNotWhatReplacedIt() async throws {
        let session = TerminalSession { _, _ in }
        defer { session.shutdown() }
        let view = session.view
        view.keeper.isMouseDown = { false }
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        func select() { view.selection.setSelection(start: Position(col: 4, row: 1), end: Position(col: 0, row: 0)) } // Backwards.
        output("ALPHA one\r\nBETA two\r\n")
        select()
        output("\u{1B}[HBRAVO")
        #expect(view.keeper.text == "ALPHA one\nBETA" && view.keeper.hasText)
        // Nobody selected what the highlight covers now, so it goes by itself.
        let deadline = ContinuousClock.now + .seconds(10)
        while view.selection.active, .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!view.selection.active && view.keeper.text == nil)
        // The same place again is a new selection.
        select()
        #expect(view.keeper.text == "BRAVO one\nBETA")
        output("\u{1B}[HGAMMA")
        // While a drag rests on the first row, SwiftTerm reports it again and again.
        view.keeper.isMouseDown = { true }
        view.selection.dragExtend(bufferPosition: Position(col: 0, row: 0))
        output("\u{1B}[5H")
        #expect(view.keeper.text == "BRAVO one\nBETA")
        view.keeper.isMouseDown = { false }
        // Selecting everything again is new, on either screen.
        for screen in ["", "\u{1B}[?1049h"] {
            output("\(screen)\u{1B}[H\u{1B}[2J")
            for word in ["DELTA", "OMEGA"] {
                output("\u{1B}[H\(word)")
                view.selectAll()
                output("\u{1B}[H.....")
                #expect(view.keeper.text == word)
            }
        }
        output("\u{1B}[?1049l")
        // What is beside the text has none, now and later.
        output("\u{1B}[H\u{1B}[2K界")
        view.selection.setSelection(start: Position(col: 2, row: 0), end: Position(col: 5, row: 0))
        #expect(view.keeper.text == "" && !view.keeper.hasText)
        output("\rnew text")
        #expect(view.keeper.text == "" && !view.keeper.hasText)
    }

    @Test func aProgramThatDrawsTheSameAgainKeepsTheSelection() {
        let session = TerminalSession { _, _ in }
        defer { session.shutdown() }
        let view = session.view
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        func select(_ row: Int = 0, to column: Int = 5) {
            view.selection.setSelection(start: Position(col: 0, row: row), end: Position(col: column, row: row))
        }
        output("ALPHA one\r\nBETA two\r\n")
        select()
        // Programs erase a line first, and what they write can arrive in two parts.
        output("\u{1B}[H\u{1B}[2K")
        #expect(view.keeper.text == "ALPHA" && view.keeper.hasText && view.keeper.look(), "Gone, but maybe not for good")
        output("\u{1B}[31mALPHA\u{1B}[m two")
        #expect(!view.keeper.look() && view.getSelection() == "ALPHA")
        // Each selection gets both looks.
        output("\u{1B}[H\u{1B}[2K")
        #expect(view.keeper.look())
        select(1, to: 4)
        output("\u{1B}[2H\u{1B}[2K")
        #expect(view.keeper.look() && view.selection.active)
        output("BETA")
        #expect(!view.keeper.look() && view.getSelection() == "BETA")
        // Text further right is not in the selection, and nor is the next line,
        // even if the first one runs over into it.
        let full = String(repeating: "X", count: view.getTerminal().cols)
        for (text, end, more) in [("ALPHA", Position(col: 8, row: 0), "\u{1B}[1;11HX"), ("ALPHA", Position(col: 0, row: 1), "\r\nB"),
                                  (full, Position(col: 0, row: 1), "B"), (full.dropLast() + " ", Position(col: 0, row: 1), "B")] {
            output("\u{1B}[H\u{1B}[2J\(text)")
            view.selection.selectNone()
            view.selection.setSelection(start: Position(col: 0, row: 0), end: end)
            output(more)
            #expect(!view.keeper.look() && view.selection.active && view.keeper.text == text)
        }
        // A line break alone is nothing to copy, whatever is written beside it.
        output("\u{1B}[H\u{1B}[2JA\r\nB")
        view.selection.setSelection(start: Position(col: 1, row: 0), end: Position(col: 0, row: 1))
        #expect(!view.keeper.hasText)
        output("\u{1B}[1;2HX")
        #expect(!view.keeper.hasText)
        output("\u{1B}[H\u{1B}[2JALPHA")
        // While a program holds back the picture, the old text is still on show.
        select()
        output("\u{1B}[?2026h\u{1B}[HBRAVO")
        #expect(view.keeper.look() && view.keeper.look() && view.selection.active && view.keeper.text == "ALPHA")
        output("\u{1B}[?2026l")
        #expect(view.keeper.look() && view.selection.active)
        #expect(!view.keeper.look() && !view.selection.active)
    }

    @Test func laterLinesNeverJoinTheSelection() {
        let session = TerminalSession { _, _ in }
        defer { session.shutdown() }
        let view = session.view
        let terminal = view.getTerminal()
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        // Select All includes the empty lines below.
        output("one\r\ntwo\r\n")
        view.selectAll()
        output("three\r\n")
        #expect(view.keeper.text == "one\ntwo")
        session.clearToStart()
        output("prompt")
        view.selectAll()
        output("\r\nlater")
        #expect(view.keeper.text == "prompt")
        // Drum's own messages are output as well.
        let history = "\u{1B}c" + String(repeating: "line\r\n", count: 600)
        output(history + "\u{1B}[A")
        view.selectAll()
        let last = view.selection.end.row - 1
        view.selection.setSelection(start: Position(col: 0, row: last), end: Position(col: 4, row: last + 1))
        #expect(view.getSelection() == "line")
        view.show("\r\n[message]\r\n")
        #expect(view.keeper.text == "line")
        // What was on the screen is gone, and the rest is in the history. Take
        // nothing then, rather than something else.
        output(history + "\u{1B}[H\u{1B}[J")
        view.selectAll()
        #expect(view.keeper.text?.hasSuffix("line\nline") == true)
        output("new")
        #expect(view.keeper.text == nil && !view.keeper.hasText && view.keeper.look() && !view.keeper.look() && !view.selection.active)
        // A space at the end of a line that runs on is one between two words.
        output(history + "\u{1B}[H\u{1B}[J" + String(repeating: "X", count: terminal.cols - 4) + "foo bar")
        view.selectAll()
        output("\u{1B}[1;\(terminal.cols)H\u{1B}[K")
        #expect(view.getSelection()?.hasSuffix("Xfoobar") == true && view.keeper.text == nil)
        // The line above the screen can lose its other half, which adds a line break.
        output("\u{1B}c" + String(repeating: "X", count: terminal.cols) + "B" + String(repeating: "\r\n", count: terminal.rows - 1))
        view.selection.setSelection(start: Position(col: terminal.cols - 1, row: 0), end: Position(col: 1, row: 1))
        #expect(view.getSelection() == "XB")
        output("\u{1B}[H\u{1B}[JB")
        #expect(view.getSelection() == "X\nB" && view.keeper.text == nil)
    }

    @Test func draggingOverTextKeepsItsStartWhileOutputArrives() throws {
        let session = TerminalSession { _, _ in }
        defer { session.shutdown() }
        let view = session.view
        view.dataReceived(slice: Array("one\r\ntwo\r\nthree\r\n".utf8)[...])
        let row = view.rowHeight
        func drag(_ type: NSEvent.EventType, toRow line: Int, column: CGFloat) throws {
            let cell = view.getOptimalFrameSize().width / CGFloat(view.getTerminal().cols)
            let point = view.convert(NSPoint(x: column * cell + 2, y: view.bounds.height - (CGFloat(line) + 0.5) * row), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseDragged(with: event) }
        }
        try drag(.leftMouseDown, toRow: 0, column: 0)
        try drag(.leftMouseDragged, toRow: 0, column: 0)
        try drag(.leftMouseDragged, toRow: 1, column: 1)
        view.dataReceived(slice: Array("\rworking".utf8)[...])
        try drag(.leftMouseDragged, toRow: 1, column: 3)
        #expect(view.selection.getSelectedText() == "one\ntwo")
    }

    /// Between the halves of a picture, a line can hold what never shows.
    @Test func copyTakesNothingHalfDrawn() async throws {
        let session = TerminalSession { _, _ in }
        defer { session.shutdown() }
        let view = session.view
        view.keeper.isMouseDown = { true }
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        func canCopy(_ text: String?) -> Bool { view.keeper.text == text && view.keeper.hasText == (text != nil) }
        func drag(to column: Int) { view.selection.dragExtend(bufferPosition: Position(col: column, row: 0)) }
        output("12345")
        view.selection.startSelection(row: 0, col: 0)
        drag(to: 4)
        output("\u{1B}[?2026h\r67")
        #expect(canCopy("1234"), "Known from before")
        drag(to: 5)
        #expect(canCopy(nil))
        output("8")
        #expect(canCopy(nil))
        output("90\u{1B}[?2026l")
        #expect(canCopy(nil), "Nobody has selected this")
        try await wait { !view.selection.active }
        // A picture that leaves the line alone makes no difference.
        view.selection.startSelection(row: 0, col: 0)
        drag(to: 4)
        output("\u{1B}[?2026h\r\nother")
        drag(to: 5)
        output("text\u{1B}[?2026l")
        #expect(canCopy("67890"))
        try await Task.sleep(for: .milliseconds(400))
        #expect(view.selection.active && canCopy("67890"))
    }

    @Test func scrollbackLengthAppliesAtOnceAndIsRemembered() throws {
        let suite = "drum.scrollback.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        defer { state.terminal.shutdown() }
        let view = state.terminal.view
        let terminal = view.getTerminal()
        func lines() -> [Substring] {
            String(decoding: terminal.getBufferAsData(), as: UTF8.self).split(separator: "\n")
        }
        #expect(state.scrollback == 500, "The default stays as it was")
        for line in 0..<900 { view.feed(text: "line \(line)\r\n") }
        #expect(!lines().contains("line 100") && lines().last == "line 899")
        state.scrollback = 1_000
        for line in 900..<1_300 { view.feed(text: "line \(line)\r\n") }
        #expect(lines().contains("line 420"), "Nothing was dropped on the way to the longer length")
        view.feed(text: "\u{1B}[3;2H\u{1B}7\u{1B}[20;1H")
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 4, row: 0))
        state.scrollback = 500
        #expect(!lines().contains("line 420") && lines().last == "line 1299")
        #expect(!view.selection.active, "It would now cover other text")
        view.feed(text: "\u{1B}8")
        #expect(terminal.buffer.x == 1 && terminal.buffer.y == 2, "The program's saved cursor stays")
        state.scrollback = 5_000
        for (saved, used) in [(nil, 5_000), (-3, 500), (1_000_000_000, 500)] as [(Int?, Int)] {
            if let saved { SettingsStore(defaults: defaults).save(saved, for: .scrollback) }
            let relaunched = AppState(defaults: defaults)
            #expect(relaunched.scrollback == used && relaunched.terminal.view.getTerminal().options.scrollback == used)
            relaunched.terminal.shutdown()
        }
    }

    @Test func aShorterScrollbackWaitsForAFullScreenProgram() {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 600, height: 300))
        let terminal = view.getTerminal()
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        view.scrollback = 1_000
        output((0..<1_200).map { "line \($0)\r\n" }.joined() + "\u{1B}[8;5H\u{1B}[?1049h")
        view.scrollback = 500
        output("full screen")
        #expect(terminal.options.scrollback == 1_000, "The history is out of sight, with the cursor it will get back")
        output("\u{1B}[?1049l")
        #expect(terminal.buffer.x == 4 && terminal.buffer.y == 7)
        #expect(terminal.options.scrollback == 500 && terminal.bufferLine(atRow: 500 + terminal.rows) == nil)
        // A longer one is there before the program prints its next line.
        output("\u{1B}[99;1H")
        let oldest = terminal.bufferLine(atRow: 0)
        output("\u{1B}[?1049h")
        view.scrollback = 1_000
        output("\u{1B}[?1049l\r\n\r\n")
        #expect(terminal.bufferLine(atRow: 0) === oldest)
        // Drum itself leaves the alternate screen when a program died in it.
        output("\u{1B}[?1049h")
        view.scrollback = 500
        view.feed(text: "\u{1B}[?1049l")
        #expect(terminal.options.scrollback == 500 && terminal.bufferLine(atRow: 500 + terminal.rows) == nil)
    }

    @Test func clearToStartKeepsOnlyTheLineBeingTyped() throws {
        let session = TerminalSession { _, _ in }
        defer { session.shutdown() }
        let view = session.view
        let terminal = view.getTerminal()
        let input = SentKeys()
        view.terminalDelegate = input
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        func text() -> String {
            String(decoding: terminal.getBufferAsData(), as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        let history = (0..<700).map { "line \($0)\r\n" }.joined()
        // The cursor saved one row further down stays on its text.
        output(history + "% typing\r\nbelow\u{1B}7\u{1B}[A\u{1B}[3D")
        view.selection.setSelection(start: Position(col: 0, row: 400), end: Position(col: 4, row: 400))
        let column = terminal.buffer.x
        for _ in 0..<2 {
            session.clearToStart()
            #expect(text() == "% typing\nbelow" && terminal.buffer.y == 0 && terminal.buffer.x == column)
            #expect(!view.canScroll && !view.selection.active && terminal.options.scrollback == 500)
        }
        output("\u{1B}8")
        #expect(terminal.buffer.y == 1 && terminal.buffer.x == 5)
        // A full line wraps with the next character, not before.
        output("\r\nabove\r\n" + String(repeating: "a", count: terminal.cols))
        session.clearToStart()
        output("b")
        #expect(text() == String(repeating: "a", count: terminal.cols) + "\nb" && terminal.buffer.y == 1)
        // One that wraps is one line to the shell, even if it began in the history.
        let long = "%" + String(repeating: "word", count: terminal.cols * (terminal.rows + 3) / 4)
        output("\r\n" + history + long)
        session.clearToStart()
        #expect(view.canScroll && text().replacingOccurrences(of: "\n", with: "") == long)
        // Output is followed again, even after scrolling up.
        output("\r\n" + history + "% ")
        view.scroll(toPosition: 0)
        session.clearToStart()
        output(history)
        #expect(view.scrollPosition == 1)
        #expect(input.bytes.isEmpty, "The program is not involved")
    }

    @Test func clearToStartWorksWhateverAProgramHasLeftHalfDone() {
        for state in ["\u{1B}[2;5r\u{1B}[?6h\u{1B}[2;1H", "\u{1B}[?69h\u{1B}[3;9s\u{1B}[4;1H", "\u{1B}[4h\u{1B}[4;1H"] {
            let session = TerminalSession { _, _ in }
            defer { session.shutdown() }
            let terminal = session.view.getTerminal()
            let input = SentKeys()
            session.view.terminalDelegate = input
            func output(_ text: String) { session.view.dataReceived(slice: Array(text.utf8)[...]) }
            output("one\r\ntwo\r\nthree\r\nfour\r\nfive\r\nsix" + state)
            let kept = terminal.bufferLine(atRow: terminal.buffer.y)?.translateToString(trimRight: true)
            let before = [terminal.buffer.scrollTop, terminal.buffer.scrollBottom, terminal.buffer.marginLeft, terminal.buffer.marginRight]
            output("\u{1B}]10;?") // A question whose end has not arrived yet.
            session.clearToStart()
            #expect(terminal.bufferLine(atRow: 0)?.translateToString(trimRight: true) == kept && terminal.buffer.y == 0)
            let region = terminal.buffer
            #expect([region.scrollTop, region.scrollBottom, region.marginLeft, region.marginRight] == before)
            #expect(input.bytes.isEmpty, "Clearing must not answer it")
        }
    }

    @Test func clearToStartMovesWholeLines() throws {
        let session = TerminalSession { _, _ in }
        defer { session.shutdown() }
        let terminal = session.view.getTerminal()
        session.view.feed(text: "old\r\n\u{1B}#6wide heading\r\n\u{1B}#5prompt")
        let prompt = try #require(terminal.bufferLine(atRow: 2))
        session.clearToStart()
        // The same line object keeps what belongs to it: size, images, prompt marks.
        #expect(terminal.bufferLine(atRow: 0) === prompt)
        #expect((1..<terminal.rows).allSatisfy { terminal.bufferLine(atRow: $0)?.hasAnyContent() == false })
        #expect(terminal.bufferLine(atRow: terminal.rows) == nil)
        // With a full history too, none of the old rows comes back as an empty one.
        session.view.feed(text: "\r\n\u{1B}#6wide" + String(repeating: "\r\nline", count: 700))
        let old = (0..<500 + terminal.rows - 1).compactMap { terminal.bufferLine(atRow: $0) }
        session.clearToStart()
        #expect((0..<terminal.rows).allSatisfy { row in !old.contains { $0 === terminal.bufferLine(atRow: row) } })
    }

    @Test func clearToStartLeavesAFullScreenProgramAlone() {
        let session = TerminalSession { _, _ in }
        defer { session.shutdown() }
        session.view.feed(text: "before\r\nprompt\u{1B}[?1049hfull screen")
        session.clearToStart()
        #expect(String(decoding: session.view.getTerminal().getBufferAsData(), as: UTF8.self).contains("full screen"))
        session.view.feed(text: "\u{1B}[?1049l")
        #expect(String(decoding: session.view.getTerminal().getBufferAsData(), as: UTF8.self).hasPrefix("before\nprompt"))
    }

    @Test func rightClickOffersTheEditCommands() throws {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        func menu(_ type: NSEvent.EventType) throws -> NSMenu? {
            let click = try #require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: type == .leftMouseDown ? .control : [],
                                                       timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let menu = view.menu(for: click)
            menu?.update()
            return menu
        }
        view.feed(text: "some text")
        let first = try #require(try menu(.rightMouseDown))
        #expect(first.items.map(\.title) == ["Copy", "Paste", "", "Select All"])
        #expect(first.items.map(\.isEnabled) == [false, true, false, true], "Nothing is selected yet")
        for (start, end) in [(2, 2), (15, 20)] { // Between two letters, and beside the text.
            view.selection.setSelection(start: Position(col: start, row: 0), end: Position(col: end, row: 0))
            #expect(try #require(try menu(.rightMouseDown)).items[0].isEnabled == false, "Copying no text would empty the clipboard")
        }
        first.performActionForItem(at: 3)
        #expect(view.selection.active)
        #expect(try #require(try menu(.rightMouseDown)).items[0].isEnabled)
        #expect(view.selection.active, "Asking for the menu keeps the selection")
        #expect(try menu(.leftMouseDown) != nil, "Control-click works as well")
        view.feed(text: "\u{1B}[?1000h")
        #expect(try menu(.leftMouseDown) == nil, "The program gets this click")
        #expect(try menu(.rightMouseDown) != nil)
    }

    /// Whether another view, window or app gets the keyboard is all the same to
    /// a program. It hears about it once, and nothing that is not so.
    @Test(arguments: ["", "\u{1B} G"]) func programsHearAboutTheFocus(with eightBitAnswers: String) async throws {
        let session = TerminalSession { view, _ in
            view.startProcess(executable: "/bin/sh", args: ["-c", "stty raw -echo; echo ready; exec cat -v"]) // It shows what it gets.
        }
        let view = session.view
        let window = FrontOrNot(contentRect: view.frame, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            session.shutdown()
            window.contentView = nil
        }
        func ask() { view.dataReceived(slice: Array("\u{1B}[?1004l\u{1B}[?1004h".utf8)[...]) }
        window.contentView = view // It gets the keyboard, and the program starts.
        try await wait { screen(session).contains("ready") }
        view.dataReceived(slice: Array(eightBitAnswers.utf8)[...])
        ask() // In: the answer.
        window.isInFront = false // Out.
        window.makeFirstResponder(nil)
        window.makeFirstResponder(view)
        ask() // Out: the answer.
        window.contentView = nil // As in a power cycle.
        window.contentView = view
        ask() // Out: the answer.
        window.isInFront = true // In.
        window.makeFirstResponder(nil) // Out, as when Find opens.
        window.isInFront = false
        window.isInFront = true
        window.makeFirstResponder(view) // In.
        window.contentView = nil // Out.
        window.contentView = view // In.
        view.send(txt: ".\n")
        try await wait { screen(session).contains(".") }
        let start = eightBitAnswers.isEmpty ? "^[[" : "M-^["
        let heard = screen(session).components(separatedBy: "ready").last?.split(separator: ".").first?.components(separatedBy: start).dropFirst()
        #expect(heard?.map { $0 == "I" ? "in" : $0 == "O" ? "out" : $0 } == ["in", "out", "out", "out", "in", "out", "in", "out", "in"])
    }

    @Test func servicesGetSelectedTextAndTypeNothing() throws {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.feed(text: "some text")
        #expect(view.validRequestor(forSendType: .string, returnType: nil) == nil, "Nothing is selected")
        #expect(!view.writeSelection(to: pasteboard, types: [.string]))
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 4, row: 0))
        #expect(view.validRequestor(forSendType: .string, returnType: nil) as? DrumTerminalView === view)
        #expect(view.validRequestor(forSendType: .string, returnType: .init("")) as? DrumTerminalView === view)
        #expect(!view.writeSelection(to: pasteboard, types: [.rtf]) && pasteboard.types?.isEmpty != false)
        #expect(view.writeSelection(to: pasteboard, types: [.rtf, .string]) && pasteboard.string(forType: .string) == "some")
        #expect(view.validRequestor(forSendType: .string, returnType: .string) == nil && view.validRequestor(forSendType: nil, returnType: .string) == nil)
    }

    @Test(arguments: [("de-DE", "de_DE.UTF-8"), ("pt-BR", "pt_BR.UTF-8"), ("zh-Hans-CN", "zh_CN.UTF-8"), ("en-GB", "en_GB.UTF-8"),
                      ("sr-Latn-RS", "sr_RS.UTF-8@latin"), ("sr-Cyrl-RS", "sr_RS.UTF-8"), ("es-Latn-ES", "es_ES.UTF-8"),
                      ("en-DE", "en_US.UTF-8"), ("tlh", "en_US.UTF-8"), ("", "en_US.UTF-8")])
    func programsUseTheMacsLanguageWhenTheSystemHasIt(language: String, expected: String) {
        #expect(TerminalSession.languageSetting(for: language, region: nil) == expected)
    }

    @Test func aLanguageWithoutARegionUsesTheMacsRegion() {
        #expect(TerminalSession.languageSetting(for: "fr", region: "CA") == "fr_CA.UTF-8")
        #expect(TerminalSession.languageSetting(for: "fr-FR", region: "CA") == "fr_FR.UTF-8")
    }

    @Test func shellSeesTheRealAppVersion() throws {
        let environment = TerminalSession.environment(shell: "/bin/sh", version: "9.8.7")
        #expect(environment.contains("TERM_PROGRAM=Drum") && environment.contains("TERM_PROGRAM_VERSION=9.8.7"))
        #expect(!TerminalSession.environment(shell: "/bin/sh", version: nil).contains { $0.hasPrefix("TERM_PROGRAM_VERSION=") },
                "An unknown version must not pass on the parent terminal's")
        let bundled = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        #expect(TerminalSession.environment(shell: "/bin/sh").contains("TERM_PROGRAM_VERSION=\(bundled)"))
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

private final class FrontOrNot: NSPanel {
    var isInFront = true {
        didSet { NotificationCenter.default.post(name: isInFront ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: self) }
    }
    override var isKeyWindow: Bool { isInFront }
}
