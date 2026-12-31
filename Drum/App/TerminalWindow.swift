import AppKit
import SwiftUI

/// A window with a tube of its own. To macOS, a tab is a window as well.
@MainActor
final class TerminalWindow: NSWindow, NSWindowDelegate {
    let tube: Tube
    private weak var windows: TerminalWindows?

    init(tube: Tube, state: AppState, windows: TerminalWindows) {
        self.tube = tube
        self.windows = windows
        super.init(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 400),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false // Its shell would be gone.
        identifier = NSUserInterfaceItemIdentifier("terminal")
        tabbingIdentifier = "terminal"
        appearance = NSAppearance(named: .darkAqua)
        contentView = NSHostingView(rootView: RootView().environment(state).environment(tube))
        delegate = self
        // It would close only the tab in front.
        standardWindowButton(.closeButton)?.target = self
        standardWindowButton(.closeButton)?.action = #selector(closeWithTabs)
        tube.terminal.closeWindow = { [weak self] in self?.closeAfterShell() ?? false }
        stayUnseenInTests()
        followTitle()
    }

    /// Itself, if it has no tabs.
    var tabs: [TerminalWindow] { tabGroup?.windows.compactMap { $0 as? TerminalWindow } ?? [self] }

    /// The title that a program sets, or Drum's, and the shell's folder.
    private func followTitle() {
        withObservationTracking {
            title = "\(tube.terminal.title) – \(tube.terminal.subtitle)"
            tab.title = tube.terminal.tabTitle
            tab.toolTip = title
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTitle() }
        }
    }

    // MARK: Tabs

    /// The + in the tab bar, which shows for windows that have this.
    override func newWindowForTab(_ sender: Any?) { windows?.openTab(in: self) }

    /// ⌘1 to ⌘8 show that tab and ⌘9 the last one, as in Safari. By the key's
    /// place, because French keyboards have the digits on Shift.
    private static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    private static let tabKey: UInt16 = 48

    /// AppKit asks the window first, and then the menus.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let (tabs, modifiers) = (tabs, event.modifierFlags.intersection([.command, .control, .option, .shift]))
        if tabs.count > 1, modifiers == .command, let index = Self.digits.firstIndex(of: event.keyCode) {
            if let tab = index == 8 ? tabs.last : tabs.dropFirst(index).first { windows?.show(tab) }
            return true
        }
        if event.keyCode == Self.tabKey, modifiers.subtracting(.shift) == .control {
            if tabs.count > 1 {
                windows?.showTab(modifiers.contains(.shift) ? -1 : 1)
                return true
            }
            // Without tabs, it is for the program. The menu would keep it.
            if firstResponder === tube.terminal.view {
                tube.terminal.view.keyDown(with: event)
                return true
            }
        }
        DrumCommands.update()
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Closing

    /// ⌘W and the × of a tab. macOS would press the red button for them.
    override func performClose(_ sender: Any?) { if windowShouldClose(self) { close() } }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard tube.terminal.foreground.isBusy else { return true }
        windows?.closeAfterAsking(self)
        return false
    }

    @objc func closeWithTabs(_ sender: Any?) { windows?.close(tabs, askingIn: self) }

    /// Its shell has ended, and in a moment it is gone.
    private var isClosing = false

    /// After `exit` or ⌃D. SwiftTerm is still in the middle of telling so.
    private func closeAfterShell() -> Bool {
        guard let windows, windows.all.contains(where: { $0 !== self && !$0.isClosing }) else { return false }
        isClosing = true
        Task { close() }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        // Else a question that is still open would wait forever, and keep all this.
        if let attachedSheet { endSheet(attachedSheet) }
        windows?.forget(self)
    }

    // MARK: Following the window

    func windowDidBecomeKey(_ notification: Notification) { windows?.came(toFront: self) }
    func windowDidMove(_ notification: Notification) { windows?.rememberFrame(of: self) }
    func windowDidResize(_ notification: Notification) { if !inLiveResize { windows?.rememberFrame(of: self) } }
    func windowDidEndLiveResize(_ notification: Notification) { windows?.rememberFrame(of: self) }
}

extension NSWindow {
    /// Tests run while someone is working on this Mac.
    func stayUnseenInTests() {
        if DrumBundle.isTesting { (alphaValue, ignoresMouseEvents) = (0, true) }
    }
}
