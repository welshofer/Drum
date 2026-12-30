import AppKit
import SwiftTerm
import Testing
@testable import Drum

/// Drum's own window with its own shell, for what only a SwiftUI scene does. The
/// tests type nothing there: it is the login shell of whoever runs them.
@Suite(.serialized) @MainActor
struct MainWindowTests {
    private func find<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { find(type, in: $0) }
    }

    private func mainWindow() async throws -> (NSWindow, TerminalSession) {
        func window() -> NSWindow? { NSApp.windows.first { $0.identifier?.rawValue == "terminal" } }
        func session() -> TerminalSession? { find(DrumTerminalView.self, in: window()?.contentView).first?.session }
        try #require(await waitUntil { session()?.isRunning == true })
        return try (#require(window()), #require(session()))
    }

    @Test func closingAsksWhileAProgramRuns() async throws {
        let (window, session) = try await mainWindow()
        session.foreground.groupInFront = { _ in getpid() } // Drum itself is such a program.
        defer { session.foreground.groupInFront = tcgetpgrp }
        try #require(await waitUntil { session.foreground.isBusy })
        try await Task.sleep(for: .milliseconds(200)) // SwiftUI has to hear about it.
        // Drum quits with its last window. If this fails, that must not be the last.
        let other = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 50), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.ignoresMouseEvents = true
        other.orderBack(nil)
        window.performClose(nil)
        let asks = try await waitUntil { window.attachedSheet != nil }
        #expect(asks)
        let buttons = find(NSButton.self, in: window.attachedSheet?.contentView)
        #expect(Set(buttons.map(\.title)) == ["Quit", "Cancel"])
        buttons.first { $0.title == "Cancel" }?.performClick(nil)
        #expect(try await waitUntil { window.attachedSheet == nil })
        #expect(window.isVisible && session.isRunning)
        if window.isVisible { other.close() }
    }

    /// SwiftUI asks only with a window that shows.
    @Test func quittingAsksEvenWhileDrumIsHidden() async throws {
        var (isHidden, answer, questions, quits) = (true, false, 0, 0)
        func delegate(isBusy: Bool) async throws -> AppDelegate {
            let delegate = AppDelegate()
            delegate.isHidden = { isHidden }
            delegate.mayEndTheProgram = { questions += 1; return answer }
            delegate.quitAgain = { quits += 1 }
            delegate.state.powerOn()
            guard isBusy else { return delegate }
            let foreground = delegate.state.terminal.foreground
            foreground.groupInFront = { _ in getpid() }
            foreground.watch(shell: 0, terminal: 0)
            try #require(await waitUntil { foreground.isBusy })
            return delegate
        }
        let hidden = try await delegate(isBusy: true)
        #expect(hidden.applicationShouldTerminate(NSApp) == .terminateCancel && questions == 1)
        #expect(!hidden.state.terminal.isShuttingDown && hidden.state.isPoweredOn, "Cancel changes nothing")
        answer = true
        #expect(hidden.applicationShouldTerminate(NSApp) == .terminateCancel && questions == 2)
        #expect(hidden.state.terminal.isShuttingDown && !hidden.state.isPoweredOn && quits == 0, "The picture goes first")
        #expect(try await waitUntil { quits == 1 })
        #expect(hidden.applicationShouldTerminate(NSApp) == .terminateNow && questions == 2)
        #expect(try await delegate(isBusy: false).applicationShouldTerminate(NSApp) == .terminateCancel && questions == 2, "Nothing runs")
        isHidden = false
        #expect(try await delegate(isBusy: true).applicationShouldTerminate(NSApp) == .terminateCancel && questions == 2, "SwiftUI has asked")
        #expect(try await waitUntil { quits == 3 })
    }

    @Test func theTitleBarShowsTitleAndFolder() async throws {
        let (window, session) = try await mainWindow()
        #expect(!session.subtitle.isEmpty)
        #expect(try await waitUntil { window.title == session.title && window.subtitle == session.subtitle })
    }

    /// For an app without a help book, macOS's own item says that there is no help.
    @Test func theHelpMenuHasHelp() throws {
        let items = try #require(NSApp.mainMenu).items.compactMap(\.submenu).flatMap(\.items)
        let help = try #require(items.first { $0.title == "Drum Help" })
        #expect(help.action != #selector(NSApplication.showHelp(_:)) && help.keyEquivalent == "?")
    }

    @Test func theViewMenuScrolls() async throws {
        let view = try await mainWindow().1.view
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
        func choose(_ title: String, _ key: NSEvent.SpecialKey) throws -> Int {
            let menu = try #require(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.item(withTitle: title) != nil })
            let index = menu.indexOfItem(withTitle: title)
            #expect(menu.items[index].keyEquivalent == String(key.unicodeScalar) && menu.items[index].keyEquivalentModifierMask.contains(.command))
            menu.performActionForItem(at: index)
            return view.getTerminal().getTopVisibleRow()
        }
        #expect(try choose("Scroll to Top", .home) == 0)
        #expect(try choose("Page Down", .pageDown) == rows)
        #expect(try choose("Scroll to Bottom", .end) == rows * 3)
        #expect(try choose("Page Up", .pageUp) == rows * 2)
        #expect(try choose("Scroll to Bottom", .end) == rows * 3)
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
