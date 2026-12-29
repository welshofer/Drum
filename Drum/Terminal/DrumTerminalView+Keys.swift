import AppKit
import SwiftTerm

extension DrumTerminalView {
    /// Typing hides the pointer, as in every text view on the Mac. It would
    /// cover text, and shows again as soon as it moves.
    func noteKeyDown(_ event: NSEvent) {
        guard let window, event.window === window, window.firstResponder === self, !event.modifierFlags.contains(.command) else { return }
        hidePointer()
        if keyClicksEnabled { soundEvents?.clickKey() }
    }

    /// AppKit offers every key with Control or Command here, before the menus.
    /// Take the ones that SwiftTerm would drop or misread, unless a menu item has
    /// them: the Mac's settings can give it any shortcut. Programs that use
    /// Kitty's protocol want to know the key itself, and SwiftTerm tells them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !hasMarkedText(), getTerminal().keyboardEnhancementFlags.isEmpty,
              let bytes = lineKey(for: event) ?? controlCharacter(for: event) else { return super.performKeyEquivalent(with: event) }
        if isTakenByMenu(event) { return true }
        selection.selectNone()
        send(bytes)
        return true
    }

    /// Everywhere on the Mac, ⌘← and ⌘→ go to the ends of the line and ⌘⌫
    /// deletes what is before the cursor. Shells do that for ⌃A, ⌃E and ⌃U, but
    /// zsh deletes the whole line. ⌃A is often tmux's prefix, and counts up in
    /// Vim, so full-screen programs get the Home and End keys instead.
    private func lineKey(for event: NSEvent) -> [UInt8]? {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return nil }
        let terminal = getTerminal()
        let (isFullScreen, isApplication) = (terminal.isCurrentBufferAlternate, terminal.applicationCursor)
        return switch event.specialKey {
        case .leftArrow: !isFullScreen ? [0x01] : isApplication ? EscapeSequences.moveHomeApp : EscapeSequences.moveHomeNormal
        case .rightArrow: !isFullScreen ? [0x05] : isApplication ? EscapeSequences.moveEndApp : EscapeSequences.moveEndNormal
        case .delete: [0x15]
        default: nil
        }
    }

    /// macOS has a control character for most keys, whatever the layout. SwiftTerm
    /// goes by the plain key and knows only Latin letters, so ⌃C would do nothing
    /// in Russian or Greek.
    private func controlCharacter(for event: NSEvent) -> [UInt8]? {
        let modifiers = event.modifierFlags
        guard modifiers.contains(.control), modifiers.isDisjoint(with: [.command, .numericPad]), event.specialKey == nil,
              !modifiers.contains(.option) || !optionSendsMeta else { return nil }
        func ascii(_ text: String?) -> UInt8? { text?.utf8.count == 1 ? text?.utf8.first : nil }
        let key = ascii(modifiers.contains(.option) ? typedWithoutControl(event) : event.charactersIgnoringModifiers)
        // Many layouts have [ and ] on Option. macOS has nothing for ⌃] there, or
        // even ⌃\, which ends a program.
        if modifiers.contains(.option), let key, (0x5B...0x5F).contains(key) { return [key & 0x1F] }
        if let typed = ascii(event.characters), typed < 0x20 { return [typed] }
        // Undo in Emacs and in shells.
        return key == UInt8(ascii: "-") || key == UInt8(ascii: "/") ? [0x1F] : nil
    }
}
