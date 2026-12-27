import AppKit
import SwiftTerm

/// Clipboard text is untrusted: a web page chooses what its Copy button
/// supplies. SwiftTerm forwards it as is, so an embedded end-of-paste sequence
/// or Ctrl-C would make the shell treat the rest as typed commands.
enum TerminalPastePolicy {
    static let start = "\u{1B}[200~"
    static let end = "\u{1B}[201~"

    /// Drops control characters, keeping tab, newline and carriage return.
    static func sanitized(_ text: String) -> String {
        String(text.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x09, 0x0A, 0x0D: true
            case 0x00...0x1F, 0x7F...0x9F: false
            default: true
            }
        })
    }
}

extension DrumTerminalView {
    /// SwiftTerm's paste with filtered text. An empty bracketed paste is still
    /// sent: programs read it as "the clipboard holds something else, an image".
    func paste(from pasteboard: NSPasteboard) {
        let text = TerminalPastePolicy.sanitized(pasteboard.string(forType: .string) ?? "")
        if getTerminal().bracketedPasteMode {
            unmarkText()
            send(txt: TerminalPastePolicy.start)
            forgetUnfinishedKey()
            send(txt: text)
            send(txt: TerminalPastePolicy.end)
        } else if text.isEmpty {
            unmarkText()
            forgetUnfinishedKey()
        } else {
            insertText(text, replacementRange: NSRange(location: 0, length: 0))
        }
    }

    /// SwiftTerm's paste also drops the last key, or the next composed character
    /// would be reported as that key. It is private, so let an empty insertion
    /// use it up while nothing can be sent.
    private func forgetUnfinishedKey() {
        guard !getTerminal().keyboardEnhancementFlags.isEmpty else { return }
        let delegate = terminalDelegate
        terminalDelegate = nil
        insertText("", replacementRange: NSRange(location: 0, length: 0))
        terminalDelegate = delegate
        // The insertion may have scrolled to the cursor, also unheard.
        session?.mirror.noteScrollActivity()
    }
}
