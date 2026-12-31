import AppKit
import SwiftTerm
import Testing
@testable import Drum

/// The app as it has started, with its menus and its window. The tests type nothing
/// there: it has the login shell of whoever runs them.
@Suite(.serialized) @MainActor
struct MainWindowTests {
    /// SwiftUI keeps it to itself, but asks it for the Dock menu.
    private func app() throws -> AppDelegate {
        let items = NSApp.delegate?.applicationDockMenu?(NSApp)?.items ?? []
        #expect(items.map(\.title) == ["New Window"])
        return try #require(items.first?.target as? AppDelegate)
    }

    private func menuItems(_ title: String) -> [NSMenuItem] {
        (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap(\.items).filter { $0.title == title }
    }

    /// SwiftUI hears of changes a moment later.
    private func isEnabled(_ title: String, _ expected: Bool = true) async throws -> Bool {
        try await waitUntil {
            DrumCommands.update() // As when the menu opens.
            return menuItems(title).first?.isEnabled == expected
        }
    }

    private func choose(_ title: String) async throws {
        try #require(await isEnabled(title), "\(title)")
        let item = try #require(menuItems(title).first)
        item.menu?.performActionForItem(at: try #require(item.menu?.index(of: item)))
    }

    @Test func theMenusOpenShowMoveAndCloseTabs() async throws {
        let windows = try app().windows
        let first = try #require(windows.all.first)
        try #require(windows.all.count == 1)
        // The new ones get a harmless program instead of a shell.
        let state = try app().state, makeTerminal = state.makeTerminal
        defer { state.makeTerminal = makeTerminal; windows.all.filter { $0 !== first }.forEach { $0.close() } }
        state.makeTerminal = { TerminalSession(startingIn: $0) { view, _ in view.startProcess(executable: "/bin/cat") } }
        try await choose("New Window")
        try #require(await waitUntil { windows.all.count == 2 })
        let second = windows.all[1]
        #expect(second.tabs == [second] && windows.front === second)
        try await choose("New Tab")
        try #require(await waitUntil { windows.all.count == 3 })
        let third = windows.all[2]
        #expect(second.tabs == [second, third] && windows.front === third)
        try await choose("Show Next Tab")
        #expect(try await waitUntil { windows.front === second })
        try await choose("Show Previous Tab")
        #expect(try await waitUntil { windows.front === third })
        try await choose("Move Tab to New Window")
        #expect(try await waitUntil { second.tabs == [second] && third.tabs == [third] })
        try await choose("Merge All Windows")
        #expect(try await waitUntil { first.tabs.count == 3 && first.tabGroup === third.tabGroup })
        // macOS could have added some of its own by now.
        for (title, key, modifiers) in [("New Window", "n", .command), ("New Tab", "t", .command), ("Close Window", "w", [.command, .shift]),
                                        ("Show Next Tab", "\t", .control), ("Show Previous Tab", "\t", [.control, .shift]),
                                        ("Move Tab to New Window", "", []), ("Merge All Windows", "", []), ("Close", "w", .command)] as [(String, String, NSEvent.ModifierFlags)] {
            let items = menuItems(title)
            #expect(items.count == 1 && items.allSatisfy { $0.keyEquivalent.lowercased() == key }, "\(title)")
            if !key.isEmpty { #expect(items.first?.keyEquivalentModifierMask == modifiers, "\(title)") }
        }
        windows.show(first)
        try await choose("Move Tab to New Window")
        try #require(await waitUntil { first.tabs == [first] })
        windows.show(third)
        try await choose("Close Window")
        #expect(try await waitUntil { windows.all == [first] }, "With its tabs, and no other")
        #expect(first.isVisible && first.tube.terminal.isRunning)
    }

    @Test func quittingAsksOnceForAllPrograms() async throws {
        let delegate = AppDelegate()
        var (answer, questions, quits) = (false, [EndingPrograms](), 0)
        delegate.mayEnd = { questions.append($0); return answer }
        delegate.quitAgain = { quits += 1 }
        delegate.state.makeTerminal = { TerminalSession(startingIn: $0) { _, _ in } }
        let tubes = (0..<3).map { _ in delegate.state.addTube() }
        tubes.forEach(delegate.state.powerOn)
        for tube in tubes[1...] {
            tube.terminal.foreground.groupInFront = { _ in getpid() } // Drum itself is such a program.
            tube.terminal.foreground.watch(shell: 0, terminal: 0)
        }
        try #require(await waitUntil { tubes[1...].allSatisfy(\.terminal.foreground.isBusy) })
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        #expect(questions == [EndingPrograms(count: 2, reason: .quit)])
        #expect(tubes.allSatisfy { !$0.terminal.isShuttingDown && $0.isPoweredOn }, "Cancel changes nothing")
        answer = true
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel && questions.count == 2)
        #expect(tubes.allSatisfy { $0.terminal.isShuttingDown && !$0.isPoweredOn } && quits == 0, "The pictures go first")
        #expect(try await waitUntil { quits == 1 })
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow && questions.count == 2, "Nothing runs any more")
    }

    @Test func theTitleBarShowsTitleAndFolder() async throws {
        let window = try #require(try app().windows.all.first), terminal = window.tube.terminal
        #expect(!terminal.subtitle.isEmpty)
        #expect(try await waitUntil { window.title == "\(terminal.title) – \(terminal.subtitle)" })
    }

    /// For an app without a help book, macOS's own item says that there is no help.
    @Test func theHelpMenuHasHelp() throws {
        let help = try #require(menuItems("Drum Help").first)
        #expect(help.action != #selector(NSApplication.showHelp(_:)) && help.keyEquivalent == "?")
    }

    @Test func theViewMenuScrolls() async throws {
        let windows = try app().windows
        let view = try #require(windows.front).tube.terminal.view
        let rows = view.getTerminal().rows
        // The shell gets none of this, not even if it has started a full-screen program.
        let recorder = SilentDelegate()
        let (shell, scrollback) = (view.terminalDelegate, view.scrollback)
        view.terminalDelegate = recorder
        defer { (view.terminalDelegate, view.scrollback) = (shell, scrollback) }
        view.feed(text: "\u{1B}c")
        view.scrollback = rows * 3
        view.feed(text: String(repeating: "line\r\n", count: rows * 4))
        // Someone can have given other shortcuts to the items.
        let usesOwnShortcuts = NSMenuItem.usesUserKeyEquivalents
        NSMenuItem.usesUserKeyEquivalents = false
        defer { NSMenuItem.usesUserKeyEquivalents = usesOwnShortcuts }
        /// Says how many rows are above the picture then.
        func row(after title: String, _ key: NSEvent.SpecialKey) async throws -> Int {
            try await choose(title)
            let item = try #require(menuItems(title).first)
            #expect(item.keyEquivalent == String(key.unicodeScalar) && item.keyEquivalentModifierMask.contains(.command))
            return view.getTerminal().getTopVisibleRow()
        }
        #expect(try await row(after: "Scroll to Top", .home) == 0)
        #expect(try await row(after: "Page Down", .pageDown) == rows)
        #expect(try await row(after: "Scroll to Bottom", .end) == rows * 3)
        #expect(try await row(after: "Page Up", .pageUp) == rows * 2)
        #expect(try await row(after: "Scroll to Bottom", .end) == rows * 3)
    }

    /// What can be chosen changes all the time, and the menu may never have been open.
    @Test func shortcutsWorkBeforeAnyoneOpensTheMenu() async throws {
        let window = try #require(try app().windows.front), terminal = window.tube.terminal
        terminal.view.feed(text: "\r\nneedle\r\nneedle\r\nneedle")
        defer { terminal.search.term = ""; terminal.search.dismiss() }
        for _ in 0..<2 {
            terminal.search.term = ""
            #expect(try await isEnabled("Find Previous", false), "There is nothing to look for yet")
            terminal.search.term = "needle"
            terminal.search.findOlder()
            let status = terminal.search.status
            try await Task.sleep(for: .milliseconds(100))
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, characters: "g",
                                                    charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5))
            #expect(window.performKeyEquivalent(with: key) || NSApp.mainMenu?.performKeyEquivalent(with: key) == true)
            #expect(try await waitUntil { terminal.search.status != status }, "\(status)")
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }
}

@MainActor private final class SilentDelegate: NSObject, @MainActor TerminalViewDelegate {
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {}
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}
