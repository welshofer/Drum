import AppKit

/// Opens and closes Drum's windows and tabs. SwiftUI's windows can be tabs, too,
/// but it has no way to open one, and before it quits it asks in each of them.
@MainActor
final class TerminalWindows {
    private let state: AppState
    private(set) var all: [TerminalWindow] = []
    private var waiting: [TerminalWindow] = []
    /// Tests replace this.
    var ask: @MainActor (EndingPrograms, NSWindow) async -> Bool = { question, window in
        await question.alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    init(state: AppState) { self.state = state }

    /// The one that menu items are for.
    var front: TerminalWindow? { all.first { $0.tube === state.current } }

    // MARK: Opening

    @discardableResult func open() -> TerminalWindow {
        let last = front
        let window = make()
        if let last, !last.styleMask.contains(.fullScreen) {
            window.setFrame(last.frame, display: false)
            window.setFrameTopLeftPoint(last.cascadeTopLeft(from: .zero))
        } else if DrumBundle.isTesting || !window.setFrameUsingName(Self.frameName) {
            window.center()
        }
        show(window)
        return window
    }

    /// To the right of the tab in front.
    @discardableResult func openTab(in host: TerminalWindow? = nil) -> TerminalWindow {
        guard let host = host ?? front else { return open() }
        let window = make()
        window.setFrame(host.frame, display: false)
        host.addTabbedWindow(window, ordered: .above)
        show(window)
        return window
    }

    private func make() -> TerminalWindow {
        let window = TerminalWindow(tube: state.addTube(), state: state, windows: self)
        all.append(window)
        return window
    }

    func show(_ window: TerminalWindow) {
        if DrumBundle.isTesting {
            // The keyboard stays with whoever is working on this Mac.
            window.orderFrontRegardless()
            window.tabGroup?.selectedWindow = window
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        came(toFront: window) // macOS says so only if Drum is the active app.
    }

    /// The next one or the one before. After the last one comes the first.
    func showTab(_ step: Int) {
        guard let front, case let tabs = front.tabs, let index = tabs.firstIndex(of: front) else { return }
        show(tabs[(index + step + tabs.count) % tabs.count])
    }

    // MARK: Closing

    /// Asks first if that ends a program.
    func close(_ closing: [TerminalWindow], askingIn window: TerminalWindow) {
        let programs = closing.filter(\.tube.terminal.foreground.isBusy).count
        guard programs > 0 else { return closing.forEach { $0.close() } }
        guard window.attachedSheet == nil else { return }
        if window.tabGroup?.selectedWindow !== window { show(window) } // The × of another tab.
        let tabs = window.tabs
        let reason: EndingPrograms.Reason = if !closing.allSatisfy(tabs.contains) { .windows }
            else if closing.count == tabs.count { .window }
            else if closing.count == 1 { .tab } else { .tabs }
        Task {
            if await ask(EndingPrograms(count: programs, reason: reason), window) { closing.forEach { $0.close() } }
        }
    }

    /// For Close Other Tabs and Close All, macOS asks each window. This makes one
    /// question of it, in the window that people see.
    func closeAfterAsking(_ window: TerminalWindow) {
        waiting.append(window)
        guard waiting.count == 1 else { return }
        Task {
            let closing = waiting
            waiting = []
            close(closing, askingIn: closing.count == 1 ? window : window.tabGroup?.selectedWindow as? TerminalWindow ?? window)
        }
    }

    /// The menu item is for the window with the keyboard. That can be the settings.
    func closeWindow(withKeyboard window: NSWindow? = NSApp.keyWindow) {
        if let window, !(window is TerminalWindow) { window.performClose(nil) } else { front?.closeWithTabs(nil) }
    }

    // MARK: Following the windows

    func forget(_ window: TerminalWindow) {
        all.removeAll { $0 === window }
        state.remove(window.tube)
    }

    func came(toFront window: TerminalWindow) { state.current = window.tube }

    /// Also the name that SwiftUI used, so the window stays where it was.
    private static let frameName = "terminal"

    /// The next first window opens where the last one was.
    func rememberFrame(of window: TerminalWindow) {
        guard !DrumBundle.isTesting, window.isVisible, !window.styleMask.contains(.fullScreen) else { return }
        window.saveFrame(usingName: Self.frameName)
    }
}

/// What Drum asks before it ends programs.
struct EndingPrograms: Equatable {
    enum Reason { case tab, tabs, window, windows, quit }
    let count: Int
    let reason: Reason

    var title: String { count == 1 ? "A program is still running" : "\(count) programs are still running" }
    var message: String {
        let when = switch reason {
        case .tab: "when you close this tab"
        case .tabs: "when you close these tabs"
        case .window: "when you close this window"
        case .windows: "when you close these windows"
        case .quit: "when Drum quits"
        }
        return count == 1 ? "It ends \(when), and what it has not saved is lost." : "They end \(when), and what they have not saved is lost."
    }

    @MainActor var alert: NSAlert {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (title, message)
        alert.addButton(withTitle: reason == .quit ? "Quit" : "Close").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.window.stayUnseenInTests()
        return alert
    }
}
