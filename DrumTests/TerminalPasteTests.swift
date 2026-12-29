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
        #expect(sent(pasting: hostile, bracketed: false) == visible.replacing("\n", with: "\r"))
        // Removing one marker must not assemble another from its neighbours.
        #expect(sent(pasting: "\u{1B}[20\u{1B}[201~1~x", bracketed: true) == "\u{1B}[200~[20[201~1~x\u{1B}[201~")
    }

    /// Without brackets a program takes a paste for typing, so Return ends its
    /// lines. A program that asks for every key is no exception.
    @Test(arguments: [0, 1, 8, 31]) func ordinaryTextArrivesWhole(enhancedKeys: Int) {
        let line = "\tindented café e\u{301} 界 👩‍👩‍👧 –"
        let text = "\(line)\r\nsecond\n\nthird\n"
        #expect(sent(pasting: text, bracketed: true, enhancedKeys: enhancedKeys) == "\u{1B}[200~\(text)\u{1B}[201~")
        #expect(sent(pasting: text, bracketed: false, enhancedKeys: enhancedKeys) == "\(line)\rsecond\r\rthird\r")
    }

    @Test func droppedFilesArriveAsPathsTheShellReadsBack() throws {
        let view = TerminalSession { _, _ in }.view
        let input = SentInput()
        view.terminalDelegate = input
        #expect(Set(view.registeredDraggedTypes).isSuperset(of: [.fileURL, .string]))
        let pasteboard = NSPasteboard(name: .init("drum.drop.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        func drop(_ items: [any NSPasteboardWriting]) -> Bool {
            input.bytes = []
            pasteboard.clearContents()
            pasteboard.writeObjects(items)
            let drag = FakeDrag(pasteboard)
            #expect(view.draggingEntered(drag) == .copy)
            return view.performDragOperation(drag)
        }
        func files(_ paths: [String]) -> [NSURL] { paths.map { NSURL(fileURLWithPath: $0) } }

        let names = ["plain.txt", "Screenshot 2026-12-27 at 9.41.00.png", "it's \"quoted\"", "$HOME `id` $(id); & | < > # !",
                     "*?[a]{b,c}~^=\\", "日本語 cafe\u{301} 👩‍👩‍👧"]
        #expect(drop(files(["/tmp/a b/plain.txt"])) && input.text == #"/tmp/a\ b/plain.txt "#)
        let paths = names.map { "/tmp/drum drop/\($0)" }
        #expect(drop(files(paths)))
        // Without the user's own startup files, whose output would mix in.
        for (shell, options) in [("/bin/sh", ["-c"]), ("/bin/bash", ["-c"]), ("/bin/zsh", ["-f", "-c"]), ("/bin/tcsh", ["-f", "-c"])] {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = options + ["/usr/bin/printf '%s\\n' \(input.text)"]
            process.environment = ["LC_ALL": "en_US.UTF-8"]
            process.standardOutput = output
            try process.run()
            let read = output.fileHandleForReading.readDataToEndOfFile()
            #expect(read == Data((paths.joined(separator: "\n") + "\n").utf8), "\(shell): \(String(decoding: read, as: UTF8.self))")
        }
        view.feed(text: "\u{1B}[?2004h")
        #expect(drop(files(["/tmp/x"])) && input.text == "\u{1B}[200~/tmp/x \u{1B}[201~", "A drop is a paste")
        #expect(drop(["https://example.com\u{03}" as NSString]) && input.text == "\u{1B}[200~https://example.com\u{1B}[201~")
        let forbidden = FakeDrag(pasteboard)
        forbidden.draggingSourceOperationMask = .link
        #expect(view.draggingEntered(forbidden) == [])
        forbidden.draggingSourceOperationMask = [.link, .copy]
        #expect(view.draggingUpdated(forbidden) == .copy, "Letting go of a key can allow it")
        // Finder refers to files by number. This one is gone.
        let vanished = NSPasteboardItem()
        vanished.setString("file:///.file/id=6571367.18446744073709551", forType: .fileURL)
        #expect(!drop([vanished] + files(["/tmp/fine"])) && input.bytes.isEmpty)
        // A line break or Ctrl-C in a file name would act as a key press.
        for name in ["line\nbreak", "ctrl\u{03}c", "escape\u{1B}[201~"] {
            #expect(!drop(files(["/tmp/fine", "/tmp/\(name)"])) && input.bytes.isEmpty)
        }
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

    /// - Parameter bracketed: Nil is no paste at all.
    @Test(arguments: [nil, false, true] as [Bool?])
    func pasteForgetsAnUnfinishedKeyInEnhancedKeyboardMode(bracketed: Bool?) throws {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let input = SentInput()
        view.terminalDelegate = input
        view.feed(text: "\u{1B}[?2004\(bracketed == true ? "h" : "l")\u{1B}[=24u")
        // Command keeps the key from inserting text, so it stays unfinished,
        // like one an input method is still composing.
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                               windowNumber: 0, context: nil, characters: "a",
                                               charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        view.keyDown(with: key)
        view.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        if let bracketed {
            paste("text", into: view)
            #expect(input.text.hasSuffix(bracketed ? "\u{1B}[200~text\u{1B}[201~" : "text") && !view.hasMarkedText())
        }
        input.bytes = []
        view.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(bracketed == nil ? input.text.contains("[97") : input.text == "\u{1B}[0;;233u", "\(input.text.debugDescription)")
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

@MainActor
private final class FakeDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(_ pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation = [.copy, .generic, .link]
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
