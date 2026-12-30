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

    /// SwiftTerm has one flag for all keys, and a hidden shortcut that flips
    /// it. Set it for each key. A release follows its press, whatever else has
    /// changed in between.
    func applyOptionSetting(to event: NSEvent) {
        guard let window, event.window === window, window.firstResponder === self else { return }
        guard event.type == .keyDown else {
            return optionAsMetaKey = pressedAsMeta.removeValue(forKey: event.keyCode) ?? optionSendsMeta
        }
        let kind = event.charactersIgnoringModifiers?.unicodeScalars.first?.properties.generalCategory
        let typesNothing = kind == .control || kind == .privateUse || event.modifierFlags.contains(.control)
        optionAsMetaKey = optionSendsMeta || typesNothing && !hasMarkedText()
        if !event.isARepeat { pressedAsMeta[event.keyCode] = optionAsMetaKey }
    }

    /// AppKit offers every key with Control or Command here, and arrows and other
    /// function keys with any, before the menus. Take the ones that SwiftTerm would
    /// drop or misread, unless a menu item has them: the Mac's settings can give it
    /// any shortcut. Programs that use Kitty's protocol want to know the key itself,
    /// and SwiftTerm tells them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !hasMarkedText(), getTerminal().keyboardEnhancementFlags.isEmpty,
              let bytes = lineKey(for: event) ?? wordKey(for: event) ?? controlCharacter(for: event) else { return super.performKeyEquivalent(with: event) }
        if isTakenByMenu(event) { return true }
        selection.selectNone()
        send(bytes)
        return true
    }

    /// ⌃⏎ opens the context menu, as everywhere on the Mac. A program that uses
    /// Kitty's protocol wants to know that key as well. It would lose a Korean
    /// syllable that is not finished yet.
    override func contextMenuKeyDown(_ event: NSEvent) {
        let isControlReturn = event.specialKey == .carriageReturn && event.heldModifiers == .control
        if isControlReturn, !hasMarkedText(), !getTerminal().keyboardEnhancementFlags.isEmpty { return keyDown(with: event) }
        super.contextMenuKeyDown(event)
    }

    /// Everywhere on the Mac, ⌘← and ⌘→ go to the ends of the line and ⌘⌫
    /// deletes what is before the cursor. Shells do that for ⌃A, ⌃E and ⌃U, but
    /// zsh deletes the whole line. ⌃A is often tmux's prefix, and counts up in
    /// Vim, so full-screen programs get the Home and End keys instead.
    private func lineKey(for event: NSEvent) -> [UInt8]? {
        guard event.heldModifiers == .command else { return nil }
        let terminal = getTerminal()
        let (isFullScreen, isApplication) = (terminal.isCurrentBufferAlternate, terminal.applicationCursor)
        return switch event.specialKey {
        case .leftArrow: !isFullScreen ? [0x01] : isApplication ? EscapeSequences.moveHomeApp : EscapeSequences.moveHomeNormal
        case .rightArrow: !isFullScreen ? [0x05] : isApplication ? EscapeSequences.moveEndApp : EscapeSequences.moveEndNormal
        case .delete: [0x15]
        default: nil
        }
    }

    /// And ⌥← and ⌥→ go by words there, and ⌥⌦ deletes one. Shells know that as
    /// Escape and a letter. Of what SwiftTerm sends, they would keep ";3D" as text.
    /// Full-screen programs do know it, and it often changes panes in tmux.
    private func wordKey(for event: NSEvent) -> [UInt8]? {
        guard event.heldModifiers == .option, !getTerminal().isCurrentBufferAlternate else { return nil }
        return switch event.specialKey {
        case .leftArrow: EscapeSequences.emacsBack
        case .rightArrow: EscapeSequences.emacsForward
        case .deleteForward: [0x1B, 0x64]
        default: nil
        }
    }

    /// macOS has a control character for most keys, whatever the layout. SwiftTerm
    /// goes by the plain key and knows only Latin letters, so ⌃C would do nothing
    /// in Russian or Greek.
    private func controlCharacter(for event: NSEvent) -> [UInt8]? {
        let modifiers = event.modifierFlags
        // SwiftTerm would send nothing at all.
        if event.specialKey == .delete, modifiers.intersection([.command, .control, .option]) == .control { return [0x7F] }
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

private extension NSEvent {
    /// Without Caps Lock, and what macOS adds for arrows and function keys.
    var heldModifiers: ModifierFlags { modifierFlags.intersection([.command, .control, .option, .shift]) }
}
