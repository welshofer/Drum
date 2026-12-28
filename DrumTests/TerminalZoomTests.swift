import AppKit
import SwiftUI
import Testing
@testable import Drum

@Suite(.serialized) @MainActor
struct TerminalZoomTests {
    @Test func theSmallestWindowKeepsTheHistoryReadable() async throws {
        let suite = "drum.window.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.terminal.shutdown() // Prevent the production login-shell path.
        let controller = NSHostingController(rootView: RootView().environment(state))
        controller.sizingOptions = .minSize // As the app's window does.
        let window = NSWindow(contentViewController: controller)
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 1280, height: 400))
        state.powerOn()
        let view = state.terminal.view
        let terminal = view.getTerminal()
        // The view starts out at another size, outside any window.
        func isLaidOut() -> Bool { view.window === window && view.bounds.width > 1_100 }
        for _ in 0..<250 where !isLaidOut() { try await Task.sleep(for: .milliseconds(20)); window.layoutIfNeeded() }
        try #require(isLaidOut())
        let columns = terminal.cols
        let history = (0..<200).map { "line \($0) " + String(repeating: "x", count: 60) }
        view.feed(text: "\u{1B}[2J\u{1B}[H" + history.map { $0 + "\r\n" }.joined())
        window.setContentSize(NSSize(width: 60, height: 40)) // The window stops at its own minimum.
        window.layoutIfNeeded()
        #expect(terminal.cols < columns && terminal.cols >= 30 && terminal.rows >= 4, "\(terminal.cols) × \(terminal.rows)")
        window.setContentSize(NSSize(width: 1280, height: 400))
        window.layoutIfNeeded()
        let kept = String(decoding: terminal.getBufferAsData(), as: UTF8.self).split(separator: "\n").map(String.init)
        #expect(kept.suffix(200) == history)
    }

    @Test func zoomClampsPersistsAndResetsForEachFont() {
        let suite = "drum.zoom.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        defer { state.terminal.shutdown() }
        for font in TerminalFontChoice.allCases {
            state.select(font)
            state.zoomFont(by: 1)
            #expect(state.fontSize == font.defaultSize + 1)
            #expect(SettingsStore(defaults: defaults).load(Double.self, for: .fontSize) == state.fontSize)
            state.zoomFont(by: 100)
            #expect(state.fontSize == 48)
            state.zoomFont(by: -100)
            #expect(state.fontSize == 8)
            state.resetFontZoom()
            #expect(state.fontSize == font.defaultSize)
        }
        state.zoomFont(by: .infinity)
        #expect(state.fontSize == state.font.defaultSize)
    }

    @Test func sliderLandsOnWholePointsWithoutRoundingSavedSizes() {
        let suite = "drum.zoom.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        SettingsStore(defaults: defaults).save(23.5, for: .fontSize)
        let state = AppState(defaults: defaults)
        defer { state.terminal.shutdown() }
        #expect(state.fontSize == 23.5 && state.sliderFontSize == 23.5, "A saved size is shown as it is")
        for (position, size) in [(15.6, 16.0), (15.4, 15), (8, 8), (48, 48)] {
            state.sliderFontSize = position
            #expect(state.fontSize == size)
            #expect(SettingsStore(defaults: defaults).load(Double.self, for: .fontSize) == size)
        }
    }

    /// ⌘= is ⌘+ without Shift. The menu can show only one of them.
    @Test func zoomsInWithoutHoldingShift() throws {
        let suite = "drum.zoom.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.terminal.shutdown() // Prevent the production login-shell path.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: RootView().environment(state))
        defer { window.contentView = nil; window.close() }
        window.layoutIfNeeded()
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: "=",
                                               charactersIgnoringModifiers: "=", isARepeat: false, keyCode: 24))
        let size = state.fontSize
        #expect(window.performKeyEquivalent(with: key))
        #expect(state.fontSize == size + 1)
        state.zoomFont(by: 100)
        #expect(window.performKeyEquivalent(with: key))
        #expect(state.fontSize == 48)
        let menu = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
        #expect(menu.filter { $0.title == "Increase Font Size" }.map(\.keyEquivalent) == ["+"])
    }

    /// macOS keeps a window that can be resized no higher than its display.
    @Test func theSettingsWindowFitsAShortDisplay() async throws {
        var settings: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" } }
        let wasOpen = settings?.isVisible == true
        defer { if !wasOpen { settings?.close() } }
        let app = try #require(NSApp.mainMenu?.items.first?.submenu)
        app.performActionForItem(at: try #require(app.items.firstIndex { $0.title.hasPrefix("Settings") }))
        for _ in 0..<150 where settings?.isVisible != true { try await Task.sleep(for: .milliseconds(20)) }
        let window = try #require(settings)
        for screen in NSScreen.screens {
            let tooHigh = CGRect(origin: screen.visibleFrame.origin, size: CGSize(width: 500, height: screen.frame.height + 100))
            #expect(window.constrainFrameRect(tooHigh, to: screen).height == screen.visibleFrame.height)
        }
        #expect(window.minSize.height <= 250, "The 2560 × 720 panel at 2× scale, less the menu bar and a Dock")
    }

    @Test func zoomAndProfileApplicationKeepPTYBufferAndTerminalModes() async throws {
        let suite = "drum.zoom.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        // Own a harmless test process; prevent the production login-shell path.
        state.terminal.shutdown()
        let view = state.terminal.view
        let window = NSPanel(contentRect: CGRect(x: 100, y: 100, width: 800, height: 300),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        window.makeFirstResponder(view)
        defer { window.orderOut(nil); window.close() }
        view.startProcess(executable: "/bin/cat", args: [])
        defer { view.terminate() }
        let pid = view.process.shellPid
        #expect(view.process.running)
        let terminal = view.getTerminal()
        state.select(TerminalFontChoice.system)
        var theme = TerminalTheme(state: state)
        theme.apply(to: view, previous: nil)
        let size = view.frame.size
        let initialRows = terminal.rows
        view.feed(text: "ZOOM_SENTINEL\u{1B}[?1h\u{1B}[?1003h\u{1B}[?1006h")
        let mouseMode = terminal.mouseMode
        for points in [1.0, 1, -1, -1] {
            state.zoomFont(by: points)
            let next = TerminalTheme(state: state)
            next.apply(to: view, previous: theme)
            theme = next
            #expect(view.getTerminal() === terminal)
            #expect(terminal.applicationCursor && terminal.mouseMode == mouseMode)
            #expect(view.process.running && view.process.shellPid == pid)
            #expect(view.frame.size == size && window.firstResponder === view)
        }
        #expect(terminal.rows == initialRows, "Zooming back restores the original geometry")
        state.apply(AppearanceProfile.factory[1])
        TerminalTheme(state: state).apply(to: view, previous: theme)
        #expect(terminal.applicationCursor && terminal.mouseMode == mouseMode)
        #expect(view.process.running && view.process.shellPid == pid)
        view.selectAll(nil)
        #expect(view.selection.getSelectedText().contains("ZOOM_SENTINEL"))
    }
}
