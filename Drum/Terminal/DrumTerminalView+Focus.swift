import AppKit

extension DrumTerminalView {
    /// Programs can ask to hear about the focus: editors then look for changed
    /// files, for example. SwiftTerm tells them when another view of the window
    /// gets the keyboard, but not when another window or app does.
    func followFocus() {
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let window { NotificationCenter.default.addObserver(self, selector: #selector(reportFocus), name: name, object: window) }
        }
        reportFocus()
    }

    @objc private func reportFocus() { getTerminal().setTerminalFocus(hasKeyboard) }

    /// SwiftTerm does not notice that it has left the window.
    private var hasKeyboard: Bool { window != nil && hasFocus }

    /// SwiftTerm goes by the view alone, even while its window is behind others.
    /// Let through what is true and new, and give a program that asks the truth.
    func corrected(_ data: ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
        let (start, letter) = (data.dropLast(), data.last)
        guard letter == 0x49 || letter == 0x4F, start.elementsEqual([0x1B, 0x5B]) || start.elementsEqual([0x9B]) else { return data }
        let isFocused = hasKeyboard
        guard keeper.isWriting || (letter == 0x49) == isFocused && isFocused != toldFocus else { return nil }
        toldFocus = isFocused
        return start + [isFocused ? 0x49 : 0x4F]
    }
}
