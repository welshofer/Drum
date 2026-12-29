import AppKit
import SwiftTerm

extension DrumTerminalView {
    /// AppKit offers every key with Control or Command here, before the menus.
    /// Take the ones that SwiftTerm would drop, unless a menu item has them: the
    /// Mac's settings can give it any shortcut. Programs that use Kitty's protocol
    /// want to know the key itself, and SwiftTerm tells them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !hasMarkedText(), getTerminal().keyboardEnhancementFlags.isEmpty,
              let character = controlCharacter(for: event) else { return super.performKeyEquivalent(with: event) }
        if isTakenByMenu(event) { return true }
        selection.selectNone()
        send([character])
        return true
    }

    /// macOS has a control character for most keys, whatever the layout. SwiftTerm
    /// goes by the plain key and knows only Latin letters, so ⌃C would do nothing
    /// in Russian or Greek.
    private func controlCharacter(for event: NSEvent) -> UInt8? {
        let modifiers = event.modifierFlags
        guard modifiers.contains(.control), modifiers.isDisjoint(with: [.command, .numericPad]), event.specialKey == nil,
              !modifiers.contains(.option) || !optionSendsMeta else { return nil }
        func ascii(_ text: String?) -> UInt8? { text?.utf8.count == 1 ? text?.utf8.first : nil }
        let key = ascii(modifiers.contains(.option) ? typedWithoutControl(event) : event.charactersIgnoringModifiers)
        // Many layouts have [ and ] on Option. macOS has nothing for ⌃] there, or
        // even ⌃\, which ends a program.
        if modifiers.contains(.option), let key, (0x5B...0x5F).contains(key) { return key & 0x1F }
        if let typed = ascii(event.characters), typed < 0x20 { return typed }
        // Undo in Emacs and in shells.
        return key == UInt8(ascii: "-") || key == UInt8(ascii: "/") ? 0x1F : nil
    }
}
