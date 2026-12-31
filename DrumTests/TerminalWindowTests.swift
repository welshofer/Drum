import AppKit
import SwiftTerm
import Testing
@testable import Drum

/// Windows and tabs with settings and shells of their own.
@Suite(.serialized) @MainActor
final class TerminalWindowTests {
    private let domain = "drum.windows.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let state: AppState
    private let windows: TerminalWindows
    /// Where each shell started.
    private var folders: [String] = []
    private var shell = ["/bin/zsh", "-f"]
    private var questions: [EndingPrograms] = []
    private var answer = false

    init() throws {
        defaults = try #require(UserDefaults(suiteName: domain))
        state = AppState(defaults: defaults)
        windows = TerminalWindows(state: state)
        state.makeTerminal = { [weak self] folder in
            TerminalSession(startingIn: folder, restartDelay: .zero) { view, path in
                guard let self else { return }
                self.folders.append(path)
                view.startProcess(executable: self.shell[0], args: Array(self.shell.dropFirst()),
                                  environment: ["PATH=/usr/bin:/bin", "TERM=xterm-256color"], currentDirectory: path)
            }
        }
        windows.ask = { [weak self] question, _ in
            self?.questions.append(question)
            return self?.answer ?? false
        }
    }

    isolated deinit {
        windows.all.forEach { $0.close() }
        defaults.removePersistentDomain(forName: domain)
    }

    // MARK: Opening

    @Test func aTabOpensNextToTheOneInFrontAndInItsFolder() async throws {
        let first = try await running(windows.open())
        #expect(first.tabs == [first] && windows.front === first)
        type("cd /private/var/tmp\r", in: first)
        try #require(await waitUntil { first.tube.terminal.subtitle == "/private/var/tmp" })
        let second = try await running(windows.openTab())
        #expect(first.tabs == [first, second] && first.tabGroup?.selectedWindow === second && windows.front === second)
        #expect(second.frame == first.frame)
        #expect(folders.last == "/private/var/tmp")
        windows.show(first)
        #expect(windows.front === first)
        first.newWindowForTab(nil) // The + in the tab bar.
        #expect(first.tabs.count == 3 && first.tabs[1] === windows.front && first.tabs[2] === second)
        #expect(state.tubes.count == 3)
        try await running(first.tabs[1])
        #expect(folders.last == "/private/var/tmp")
    }

    @Test func aNewWindowOpensBesideTheOneInFront() async throws {
        let first = windows.open()
        let second = windows.open()
        #expect(first.tabs == [first] && second.tabs == [second] && windows.front === second)
        #expect(second.frame.size == first.frame.size && second.frame.origin != first.frame.origin)
        #expect(windows.all.allSatisfy { $0.frame.width == 1280 }, "The picture has no say in its size")
        #expect(first.tube.terminal !== second.tube.terminal && first.tube.terminal.view !== second.tube.terminal.view)
        // Someone clicks on the other one.
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: first)
        #expect(windows.front === first)
    }

    /// There is no room for more, and "Drum" on each of them would not help.
    @Test func titlesTellTabsApart() async throws {
        let window = try await running(windows.open())
        let terminal = window.tube.terminal
        terminal.hostCurrentDirectoryUpdate(source: terminal.view, directory: "file:///private/var/tmp")
        #expect(try await waitUntil { window.title == "Drum – /private/var/tmp" && window.tab.title == "tmp" })
        _ = try await sleeper(in: window)
        #expect(try await waitUntil { window.tab.title == "sleep" })
        terminal.view.feed(text: "\u{1B}]2;notes.txt\u{7}")
        #expect(try await waitUntil { window.title.hasPrefix("notes.txt – ") && window.tab.title == "notes.txt" })
    }

    @Test func settingsAreForAllTabsAndForLaterOnes() {
        var views = [windows.open(), windows.openTab()].map(\.tube.terminal.view)
        state.optionAsMeta = false
        #expect(views.allSatisfy { !$0.optionSendsMeta })
        state.scrollback = 5_000
        #expect(views.allSatisfy { $0.getTerminal().options.scrollback == 5_000 })
        (state.sound.keyClick.enabled, state.sound.keyClick.volume) = (true, 1)
        #expect(views.allSatisfy { $0.keyClicksEnabled })
        views = [windows.openTab().tube.terminal.view]
        #expect(views.allSatisfy { !$0.optionSendsMeta && $0.getTerminal().options.scrollback == 5_000 && $0.keyClicksEnabled })
    }

    // MARK: Showing

    @Test func keysShowTheOtherTabs() async throws {
        let first = windows.open()
        func press(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = .command) throws -> Bool {
            let window = try #require(windows.front), character = keyCode == 48 ? "\t" : "&"
            return window.performKeyEquivalent(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode)))
        }
        #expect(try !press(18), "A window without tabs leaves them to the program")
        let tabs = [first] + (0..<9).map { _ in windows.openTab() }
        #expect(first.tabs == tabs)
        for (keyCode, index) in zip([18, 19, 20, 21, 23, 22, 26, 28, 25] as [UInt16], [0, 1, 2, 3, 4, 5, 6, 7, 9]) {
            #expect(try press(keyCode) && windows.front === tabs[index] && first.tabGroup?.selectedWindow === tabs[index])
        }
        #expect(try !press(18, [.command, .option]) && windows.front === tabs[9])
        windows.showTab(1)
        #expect(windows.front === first, "After the last one comes the first")
        windows.showTab(-1)
        #expect(windows.front === tabs[9])
        for tab in tabs[2...] { tab.close() }
        windows.show(first)
        #expect(try press(20) && windows.front === first, "There is no third one")
        #expect(try press(48, .control) && windows.front === tabs[1])
        #expect(try press(48, [.control, .shift]) && windows.front === first)
        // Without tabs, it is for the program, if that has the keyboard.
        tabs[1].close()
        let keys = SentKeys()
        first.tube.terminal.view.terminalDelegate = keys
        first.tube.terminal.view.feed(text: "\u{1B}[>1u") // Kitty's protocol. Others never hear of this key.
        #expect(try await waitUntil { first.firstResponder === first.tube.terminal.view })
        #expect(try press(48, .control) && keys.text == "\u{1B}[9;5u")
        first.makeFirstResponder(nil)
        #expect(try !press(48, .control) && keys.text == "\u{1B}[9;5u")
    }

    /// Only the tab in front costs anything, and it is up to date when it comes back.
    @Test func aTabInTheBackgroundTakesNoPictures() async throws {
        let first = try await running(windows.open()), second = try await running(windows.openTab())
        let (hidden, shown) = (first.tube.terminal, second.tube.terminal)
        #expect(try await waitUntil { shown.mirror.isVisible && shown.mirror.image != nil && !hidden.mirror.isVisible })
        let old = hidden.mirror.image
        hidden.view.feed(text: "news")
        try await Task.sleep(for: .milliseconds(300))
        #expect(hidden.mirror.image === old)
        windows.showTab(1)
        #expect(try await waitUntil { hidden.mirror.isVisible && hidden.mirror.image !== old && !shown.mirror.isVisible })
    }

    // MARK: Closing

    @Test func oneQuestionForAllProgramsThatWouldEnd() async throws {
        let first = try await running(windows.open()), second = try await running(windows.openTab())
        #expect(first.windowShouldClose(first), "Nothing would be lost")
        let sleepers = try await [sleeper(in: first), sleeper(in: second)]
        second.performClose(nil)
        #expect(try await waitUntil { questions == [EndingPrograms(count: 1, reason: .tab)] })
        first.standardWindowButton(.closeButton)?.performClick(nil)
        #expect(try await waitUntil { questions.count == 2 })
        #expect(questions.last == EndingPrograms(count: 2, reason: .window) && windows.front === first)
        #expect(windows.all == [first, second] && sleepers.allSatisfy(exists), "Cancel changes nothing")
        answer = true
        second.performClose(nil)
        #expect(try await waitUntil { windows.all == [first] && !exists(sleepers[1]) })
        #expect(exists(sleepers[0]) && first.tube.terminal.isRunning && state.tubes.count == 1 && windows.front === first)
        first.performClose(nil)
        #expect(try await waitUntil { windows.all.isEmpty && !exists(sleepers[0]) })
        #expect(questions.suffix(2) == [EndingPrograms(count: 1, reason: .tab), EndingPrograms(count: 1, reason: .window)])
        #expect(state.current == nil)
    }

    /// For "Close Other Tabs", macOS asks each of them.
    @Test func closingSeveralTabsAtOnceTakesOneQuestion() async throws {
        let first = try await running(windows.open()), others = try await [running(windows.openTab()), running(windows.openTab())]
        let another = try await running(windows.open())
        for window in others + [another] { _ = try await sleeper(in: window) }
        windows.show(first)
        #expect(others.allSatisfy { !$0.windowShouldClose($0) })
        #expect(try await waitUntil { !questions.isEmpty })
        #expect(windows.front === first, "It is about none of them alone")
        #expect((others + [another]).allSatisfy { !$0.windowShouldClose($0) })
        #expect(try await waitUntil { questions.count == 2 })
        answer = true
        #expect(others.allSatisfy { !$0.windowShouldClose($0) })
        #expect(try await waitUntil { windows.all == [first, another] })
        #expect(questions == [EndingPrograms(count: 2, reason: .tabs), EndingPrograms(count: 3, reason: .windows), EndingPrograms(count: 2, reason: .tabs)])
    }

    /// The menu item is for the window with the keyboard, and that can be the settings.
    @Test func closeWindowIsForTheOneWithTheKeyboard() async throws {
        let terminal = windows.open()
        let settings = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 50), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        settings.stayUnseenInTests()
        settings.orderFrontRegardless()
        windows.closeWindow(withKeyboard: settings)
        #expect(!settings.isVisible && windows.all == [terminal])
        windows.closeWindow(withKeyboard: terminal)
        #expect(windows.all.isEmpty)
    }

    @Test func theQuestionSaysWhatEnds() {
        let alert = EndingPrograms(count: 1, reason: .tab).alert
        #expect(alert.messageText == "A program is still running")
        #expect(alert.informativeText == "It ends when you close this tab, and what it has not saved is lost.")
        #expect(alert.buttons.map(\.title) == ["Close", "Cancel"])
        #expect(EndingPrograms(count: 2, reason: .windows).message == "They end when you close these windows, and what they have not saved is lost.")
        let quitting = EndingPrograms(count: 3, reason: .quit).alert
        #expect(quitting.messageText == "3 programs are still running")
        #expect(quitting.informativeText == "They end when Drum quits, and what they have not saved is lost.")
        #expect(quitting.buttons.map(\.title) == ["Quit", "Cancel"])
    }

    /// The shell can end while the question is on the screen.
    @Test func theQuestionGoesWithItsWindow() async throws {
        let first = try await running(windows.open()), second = try await running(windows.openTab())
        let ask = TerminalWindows(state: state).ask
        var answers: [Bool] = []
        windows.ask = { question, window in
            answers.append(await ask(question, window))
            return answers[0]
        }
        _ = try await sleeper(in: second)
        second.performClose(nil)
        #expect(try await waitUntil { second.attachedSheet?.isVisible == true })
        let sheet = try #require(second.attachedSheet)
        second.performClose(nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(second.attachedSheet === sheet && second.sheets.count == 1, "One is enough")
        type("\u{3}exit\r", in: second)
        #expect(try await waitUntil { windows.all == [first] && !sheet.isVisible && answers == [false] })
    }

    @Test func closingEndsTheShellAndItsPrograms() async throws {
        let first = try await running(windows.open()), second = try await running(windows.openTab())
        let process = try #require(second.tube.terminal.view.process)
        let pids = try await [process.shellPid, sleeper(in: second)]
        #expect(fcntl(process.childfd, F_GETFD) & FD_CLOEXEC != 0, "The shells of other tabs have no hand on it")
        second.close()
        #expect(try await waitUntil(for: .seconds(2)) { !pids.contains(where: exists) }, "Nobody has to force them")
        #expect(windows.all == [first] && first.tube.terminal.isRunning)
    }

    @Test func aClosedTabLeavesNothingInMemory() async throws {
        let first = windows.open()
        weak var (window, tube, view): (TerminalWindow?, Tube?, DrumTerminalView?)
        /// Without Swift's tasks, but with everything that macOS does in between.
        func wait() { RunLoop.main.run(until: .now + 0.3) }
        func openAndClose() {
            let second = windows.openTab()
            (window, tube, view) = (second, second.tube, second.tube.terminal.view)
            state.powerOn(second.tube)
            wait()
            #expect(view?.window === second && second.tube.terminal.isRunning)
            second.close()
            wait()
        }
        autoreleasepool(invoking: openAndClose)
        #expect(try await waitUntil { window == nil && tube == nil && view == nil }, "\(window != nil) \(tube != nil) \(view != nil)")
        #expect(windows.all == [first])
    }

    @Test func aShellThatHoldsOutEndsAsWell() async throws {
        let window = try await running(windows.open())
        let pid = window.tube.terminal.view.process.shellPid
        type("trap '' HUP TERM; echo READY\r", in: window)
        #expect(try await waitUntil { screen(of: window).components(separatedBy: "READY").count > 2 })
        window.close()
        #expect(try await waitUntil { !exists(pid) })
    }

    // MARK: Shells that end by themselves

    @Test func exitClosesAllButTheLastWindow() async throws {
        let first = try await running(windows.open()), second = try await running(windows.openTab())
        type("exit\r", in: first)
        #expect(try await waitUntil { windows.all == [second] })
        #expect(folders.count == 2 && windows.front === second)
        type("exit 3\r", in: second)
        #expect(try await waitUntil { folders.count == 3 && second.tube.terminal.isRunning })
        #expect(windows.all == [second] && screen(of: second).contains("shell exited (exit 3)"))
    }

    @Test func oneWindowStaysWhenTheLastShellsEndTogether() async throws {
        let last = try await [running(windows.open()), running(windows.openTab())]
        for window in last {
            let terminal = window.tube.terminal
            terminal.hasInput = true
            terminal.processTerminated(source: terminal.view, exitCode: 0)
        }
        #expect(try await waitUntil { windows.all == [last[1]] })
        try await Task.sleep(for: .milliseconds(200))
        #expect(windows.all == [last[1]])
    }

    /// It has something to say, and someone should get to see that.
    @Test func aShellThatFailsOrIsKilledLeavesItsTabOpen() async throws {
        let first = try await running(windows.open()), second = try await running(windows.openTab())
        type("true\r", in: second)
        kill(second.tube.terminal.view.process.shellPid, SIGKILL)
        #expect(try await waitUntil { folders.count == 3 && second.tube.terminal.isRunning })
        shell = ["/usr/bin/false"] // Nobody has typed anything into the next one.
        type("exit\r", in: first)
        #expect(try await waitUntil { windows.all == [second] })
        let third = windows.openTab()
        #expect(try await waitUntil { screen(of: third).contains("not restarting") })
        #expect(windows.all == [second, third] && questions.isEmpty)
    }

    // MARK: Helpers

    @discardableResult private func running(_ window: TerminalWindow) async throws -> TerminalWindow {
        try #require(await waitUntil { window.tube.terminal.isRunning && window.tube.isPoweredOn && screen(of: window).contains("%") })
        return window
    }

    private func type(_ text: String, in window: TerminalWindow) {
        window.tube.terminal.view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func screen(of window: TerminalWindow) -> String {
        String(decoding: window.tube.terminal.view.getTerminal().getBufferAsData(), as: UTF8.self)
    }

    /// A program that has the terminal, and that Drum has noticed.
    private func sleeper(in window: TerminalWindow) async throws -> pid_t {
        let terminal = window.tube.terminal
        type("sleep 300\r", in: window)
        try #require(await waitUntil { terminal.foreground.isBusy })
        return tcgetpgrp(terminal.view.process.childfd)
    }

    private func exists(_ process: pid_t) -> Bool { kill(process, 0) == 0 }

    private func waitUntil(for duration: Duration = .seconds(10), _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + duration
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }
}
