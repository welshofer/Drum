import AppKit
import SwiftUI
import Testing
@testable import Drum

@Suite(.serialized) @MainActor
struct TerminalZoomTests {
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
