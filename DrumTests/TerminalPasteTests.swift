import AppKit
import SwiftTerm
import Testing
@testable import Drum

@Suite(.serialized) @MainActor
struct TerminalPasteTests {
    /// A private pasteboard: these tests never touch the user's clipboard.
    private func paste(_ text: String?, into view: DrumTerminalView) {
        let pasteboard = NSPasteboard(name: .init("drum.paste.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        if let text { pasteboard.setString(text, forType: .string) }
        view.paste(from: pasteboard)
        #expect(pasteboard.string(forType: .string) == text, "Pasting must not rewrite the clipboard")
    }

    private func sent(pasting text: String?, bracketed: Bool, enhancedKeys: Int = 0) -> String {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let input = SentInput()
        view.terminalDelegate = input
        view.feed(text: "\u{1B}[=\(enhancedKeys)u")
        if bracketed { view.feed(text: "\u{1B}[?2004h") }
        paste(text, into: view)
        return input.text
    }

    @Test func copiedTextCannotEndThePasteOrInterruptTheShell() {
        // Two ways out of a paste: its own end marker, and Ctrl-C.
        let hostile = "echo hello\u{1B}[201~\nfirst-command\n\u{03}second-command\n\u{9B}201~\u{7F}\u{00}"
        let visible = "echo hello[201~\nfirst-command\nsecond-command\n201~"
        #expect(sent(pasting: hostile, bracketed: true) == "\u{1B}[200~\(visible)\u{1B}[201~")
        #expect(sent(pasting: hostile, bracketed: false) == visible)
        // Removing one marker must not assemble another from its neighbours.
        #expect(sent(pasting: "\u{1B}[20\u{1B}[201~1~x", bracketed: true) == "\u{1B}[200~[20[201~1~x\u{1B}[201~")
    }

    @Test func ordinaryTextPastesUnchanged() {
        let text = "\tindented café e\u{301} 界 👩‍👩‍👧 –\r\nsecond line\n"
        #expect(sent(pasting: text, bracketed: true) == "\u{1B}[200~\(text)\u{1B}[201~")
        #expect(sent(pasting: text, bracketed: false) == text)
    }

    @Test func pasteWithNoTextIsStillAnnounced() {
        // Programs take an empty bracketed paste as a cue to read an image.
        for text in [nil, "", "\u{03}\u{1B}"] as [String?] {
            for keys in [0, 1, 24] {
                #expect(sent(pasting: text, bracketed: true, enhancedKeys: keys) == "\u{1B}[200~\u{1B}[201~")
                #expect(sent(pasting: text, bracketed: false, enhancedKeys: keys).isEmpty, "No key was pressed")
            }
        }
    }

    @Test(arguments: [0, 24])
    func pasteReportsScrollingBackToTheCursor(enhancedKeys: Int) {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let input = SentInput()
        view.terminalDelegate = input
        view.feed(text: String(repeating: "line\r\n", count: 100) + "\u{1B}[?2004h\u{1B}[=\(enhancedKeys)u")
        view.scroll(toPosition: 0)
        #expect(view.scrollPosition < 1)
        input.scrolls = 0
        paste("text", into: view)
        #expect(view.scrollPosition == 1 && input.scrolls > 0, "The scroll bar fades only when Drum hears about scrolling")
    }

    @Test(arguments: [false, true])
    func pasteForgetsAnUnfinishedKeyInEnhancedKeyboardMode(pasting: Bool) throws {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let input = SentInput()
        view.terminalDelegate = input
        view.feed(text: "\u{1B}[?2004h\u{1B}[=24u")
        // Command keeps the key from inserting text, so it stays unfinished,
        // like one an input method is still composing.
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                               windowNumber: 0, context: nil, characters: "a",
                                               charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        view.keyDown(with: key)
        view.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        if pasting {
            paste("text", into: view)
            #expect(input.text.hasSuffix("\u{1B}[200~text\u{1B}[201~") && !view.hasMarkedText())
        }
        input.bytes = []
        view.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(input.text.contains("[97") == !pasting, "\(input.text.debugDescription)")
    }
}

@MainActor
private final class SentInput: NSObject, @MainActor TerminalViewDelegate {
    var bytes: [UInt8] = []
    var scrolls = 0
    var text: String { String(decoding: bytes, as: UTF8.self) }
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) { bytes.append(contentsOf: data) }
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) { scrolls += 1 }
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}
