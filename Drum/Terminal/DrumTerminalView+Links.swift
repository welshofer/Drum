import AppKit

extension DrumTerminalView {
    /// While Command is held over a link, SwiftTerm shows in a label where it leads.
    var linkLabel: NSTextField? { subviews.lazy.compactMap { $0 as? NSTextField }.first }

    /// SwiftTerm changes the label without a word, so the CRT picture has to look.
    /// It also keeps the label when Command is released while another view or app
    /// has the keyboard.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        guard subview is NSTextField else { return }
        Task { [weak self, weak subview] in
            while let self, let subview, subview.superview === self {
                if !isCommandHeld() { return leaveLink() }
                session?.mirror.look()
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    /// For SwiftTerm, it is as if the mouse had left.
    private func leaveLink() {
        let event = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0,
                                           context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
        if let event { mouseExited(with: event) }
    }
}
