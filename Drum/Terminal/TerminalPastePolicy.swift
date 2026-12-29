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

    /// The same as someone would type it, with Return at the end of a line. A
    /// line feed is ⌃J, which joins lines in nano.
    static func typed(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
    }

    /// Dropped files become shell arguments, each followed by a space. Anything
    /// else is pasted as text. A control character in a file name would act as
    /// a key press, so such a drop is refused.
    static func dropped(from pasteboard: NSPasteboard) -> String? {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !files.isEmpty else { return pasteboard.string(forType: .string) }
        // A file that vanished while it was dragged leaves an empty path.
        let usable = files.allSatisfy { file in
            file.isFileURL && file.path.hasPrefix("/") &&
                !file.path.unicodeScalars.contains { $0.properties.generalCategory == .control }
        }
        guard usable else { return nil }
        return files.map { quoted($0.path) + " " }.joined()
    }

    /// Backslashes work in every shell, unlike quotation marks around the path.
    private static func quoted(_ path: String) -> String {
        path.replacingOccurrences(of: #"[^A-Za-z0-9/_.,:@%+\-\x{80}-\x{10FFFF}]"#, with: #"\\$0"#, options: .regularExpression)
    }
}

extension DrumTerminalView {
    /// Filtered text, sent as it is: SwiftTerm would make a key press of it for a
    /// program that asks for every key in Kitty's protocol, and lose it. An empty
    /// bracketed paste is still sent: programs read it as "the clipboard holds
    /// something else, an image".
    func paste(from pasteboard: NSPasteboard) { paste(pasteboard.string(forType: .string) ?? "") }

    private func paste(_ unfiltered: String) {
        let text = TerminalPastePolicy.sanitized(unfiltered)
        unmarkText()
        if getTerminal().bracketedPasteMode {
            send(txt: TerminalPastePolicy.start + text + TerminalPastePolicy.end)
        } else if !text.isEmpty {
            send(txt: TerminalPastePolicy.typed(text))
        }
        forgetUnfinishedKey()
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }

    /// The keys held down can allow or forbid copying at any time.
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let text = TerminalPastePolicy.dropped(from: sender.draggingPasteboard) else { return false }
        window?.makeFirstResponder(self)
        paste(text)
        return true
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
