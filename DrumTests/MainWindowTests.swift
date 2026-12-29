import AppKit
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

    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }
}
