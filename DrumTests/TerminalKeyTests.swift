import AppKit
import SwiftTerm
import Testing
@testable import Drum

@Suite(.serialized) @MainActor
final class TerminalKeyTests {
    private let session = TerminalSession { _, _ in }
    private let sent = SentBytes()
    private var monitor: ((NSEvent) -> NSEvent?)?
    private let window = TestWindow(contentRect: CGRect(x: 100, y: 100, width: 480, height: 240),
                                    styleMask: .titled, backing: .buffered, defer: false)

    init() {
        session.view.addKeyMonitor = { [weak self] in
            self?.monitor = $1
            return nil
        }
        session.view.isTakenByMenu = { _ in false } // Whatever shortcuts this Mac has.
        window.contentView = session.view
        session.view.terminalDelegate = sent
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(session.view)
    }

    isolated deinit {
        session.mirror.stop()
        window.contentView = nil
        window.close()
    }

    @Test func heldLettersRepeat() throws {
        let key = "ApplePressAndHoldEnabled"
        #expect(UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)[key] as? Bool == false)
        // Someone can want the accents in all apps, or use a layout where this key is no "e".
        guard !UserDefaults.standard.bool(forKey: key),
              ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(session.view.inputContext?.selectedKeyboardInputSource) else { return }
        let typed = try [false, true, true, true].map { isRepeat in
            sent.bytes = []
            // A real key event, because only for those does macOS offer accents.
            session.view.inputContext?.activate()
            let press = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 14, keyDown: true))
            press.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
            window.sendEvent(try #require(NSEvent(cgEvent: press)))
            return sent.bytes
        }
        #expect(typed == Array(repeating: [UInt8(ascii: "e")], count: 4))
    }

    /// What the Mac's layouts have for these keys, without and with Control.
    @Test(arguments: [("Russian ⌃C", "с", "\u{3}", "\u{3}"), ("Greek ⌃D", "δ", "\u{4}", "\u{4}"), ("Hebrew ⌃Z", "ז", "\u{1A}", "\u{1A}"),
                      ("US ⌃C", "c", "\u{3}", "\u{3}"), ("US ⌃6", "6", "6", "\u{1E}"), ("US ⌃-", "-", "\u{1F}", "\u{1F}"), ("US ⌃/", "/", "/", "\u{1F}"),
                      ("German ⌃-", "-", "-", "\u{1F}"), ("Swedish ⌃⇧7", "/", "7", "\u{1F}"), ("Dvorak-QWERTY ⌃Z", "z", "/", "\u{1A}")])
    func controlWorksInEveryLayout(name: String, key: String, typed: String, expected: String) throws {
        let modifiers: NSEvent.ModifierFlags = name.contains("⇧") ? [.control, .shift] : .control
        try press(key, typing: typed, with: modifiers)
        #expect(sent.text == expected)
        session.view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(try !press(key, typing: typed, with: modifiers), "An input method is composing")
        session.view.unmarkText()
        window.makeFirstResponder(nil)
        #expect(try !press(key, typing: typed, with: modifiers), "Typing goes elsewhere, as in the find bar")
        window.makeFirstResponder(session.view)
        session.view.feed(text: "\u{1B}[>1u")
        #expect(try !press(key, typing: typed, with: modifiers), "Kitty's protocol")
        #expect(sent.text == "\u{1B}[\(key.unicodeScalars.first!.value);\(modifiers.contains(.shift) ? 6 : 5)u")
    }

    /// ⌃] on a German, a Swedish and a Spanish keyboard, and what macOS has for it.
    @Test(arguments: [("6", "\u{1D}"), ("9", "9"), ("ç", "\u{1C}")]) func controlReachesBracketsOnTheOptionKey(key: String, typed: String) throws {
        session.view.typedWithoutControl = { _ in "]" }
        session.view.optionSendsMeta = false
        try press(key, typing: typed, with: [.control, .option])
        #expect(sent.text == "\u{1D}")
        session.view.optionSendsMeta = true
        try press(key, typing: typed, with: [.control, .option])
        #expect(sent.text == "\u{1B}\(key)", "Meta")
    }

    @Test func commandMovesAndDeletesByLine() throws {
        let (left, right, delete) = ("\u{F702}", "\u{F703}", "\u{7F}")
        func texts() throws -> [String] {
            try [left, right, delete].map { try press($0, typing: $0, with: .command) ? sent.text : "not taken" }
        }
        session.view.feed(text: "text")
        session.view.selectAll()
        #expect(try texts() == ["\u{1}", "\u{5}", "\u{15}"])
        #expect(!session.view.selection.active, "As with any other key")
        session.view.feed(text: "\u{1B}[?1049h")
        #expect(try texts() == ["\u{1B}[H", "\u{1B}[F", "\u{15}"], "Full-screen programs may use ⌃A for something else")
        session.view.feed(text: "\u{1B}[?1h")
        #expect(try texts() == ["\u{1B}OH", "\u{1B}OF", "\u{15}"])
        #expect(try !press(left, typing: left, with: [.command, .shift]))
        session.view.feed(text: "\u{1B}[>3u")
        #expect(try !press(left, typing: left, keyCode: 123, with: [.command, .function, .numericPad]))
        #expect(sent.text == "\u{1B}[1;9D", "Kitty's protocol has a name for ⌘")
    }

    /// Enter there types the same character as ⌃C.
    @Test(arguments: [true, false]) func optionMovesAndDeletesByWord(optionSendsMeta: Bool) throws {
        session.view.optionSendsMeta = optionSendsMeta
        func texts(with modifiers: NSEvent.ModifierFlags = .option) throws -> [String] {
            try [("\u{F702}", UInt16(123)), ("\u{F703}", 124), ("\u{F728}", 117)].map {
                try press($0.0, typing: $0.0, keyCode: $0.1, with: modifiers.union(.function))
                return sent.text
            }
        }
        session.view.feed(text: "text")
        session.view.selectAll()
        #expect(try texts() == ["\u{1B}b", "\u{1B}f", "\u{1B}d"])
        #expect(!session.view.selection.active, "As with any other key")
        #expect(try texts(with: [.option, .shift]) == ["\u{1B}[1;4D", "\u{1B}[1;4C", "\u{1B}[3;4~"])
        #expect(try texts(with: []) == ["\u{1B}[D", "\u{1B}[C", "\u{1B}[3~"])
        session.view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(try !press("\u{F702}", typing: "\u{F702}", keyCode: 123, with: [.option, .function]), "An input method is composing")
        session.view.unmarkText()
        for change in ["\u{1B}[?1049h", "\u{1B}[?1049l\u{1B}[>1u"] {
            session.view.feed(text: change)
            #expect(try texts() == ["\u{1B}[1;3D", "\u{1B}[1;3C", "\u{1B}[3;3~"], "Tmux and others know the keys themselves")
        }
    }

    @Test func deleteWorksWithControl() throws {
        let cases: [(NSEvent.ModifierFlags, String)] = [(.control, "\u{7F}"), ([.control, .shift], "\u{7F}"), ([.control, .option], "\u{1B}\u{7F}")]
        for (modifiers, expected) in cases {
            try press("\u{7F}", typing: "\u{7F}", with: modifiers)
            #expect(sent.text == expected)
        }
    }

    /// Control-Return. In the Mac's settings, someone can choose another key for it.
    @Test func theKeyForTheContextMenuIsLeftToTheMac() throws {
        let next = MenuKeys()
        next.nextResponder = session.view.nextResponder
        session.view.nextResponder = next
        func key(_ character: String, _ code: UInt16, with modifiers: NSEvent.ModifierFlags = .control) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
        }
        #expect(try !press("\r", typing: "\r", keyCode: 36, with: .control) && sent.bytes.isEmpty)
        session.view.contextMenuKeyDown(try key("\r", 36))
        #expect(next.count == 1 && sent.bytes.isEmpty)
        session.view.feed(text: "\u{1B}[>1u")
        session.view.contextMenuKeyDown(try key("\r", 36))
        #expect(next.count == 1 && sent.text == "\u{1B}[13;5u", "The program wants to know it")
        session.view.contextMenuKeyDown(try key("m", 46))
        session.view.contextMenuKeyDown(try key("\r", 36, with: [.control, .shift]))
        #expect(next.count == 3 && sent.text == "\u{1B}[13;5u")
        session.view.setMarkedText("녕", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        session.view.contextMenuKeyDown(try key("\r", 36))
        #expect(next.count == 4 && sent.text == "\u{1B}[13;5u" && session.view.hasMarkedText())
    }

    /// A dead key and a letter, or giving up after the dead key.
    @Test(arguments: ["é", ""]) func composingLeavesNoTraceInOtherKeys(composed: String) throws {
        let view = session.view, noRange = NSRange(location: NSNotFound, length: 0)
        func texts() throws -> [String] {
            let keys: [(String, UInt16, NSEvent.ModifierFlags)] = [("\u{F700}", 126, .shift), ("\u{F729}", 115, .control), ("\u{F708}", 96, .option), ("\u{F702}", 123, .option), ("\u{F704}", 122, [])]
            return try keys.map { key, code, modifiers in
                try press(key, typing: key, keyCode: code, with: modifiers.union(.function))
                return sent.text
            }
        }
        view.feed(text: "\u{1B}[?1049h")
        let expected = ["\u{1B}[1;2A", "\u{1B}[1;5H", "\u{1B}[15;3~", "\u{1B}[1;3D", "\u{1B}OP"]
        #expect(try texts() == expected)
        view.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange)
        sent.bytes = []
        if composed.isEmpty { view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: noRange) } else { view.insertText(composed, replacementRange: noRange) }
        #expect(sent.text == composed && !view.hasMarkedText())
        #expect(try texts() == expected)
    }

    @Test func controlLeavesTheKeypadAlone() throws {
        for (key, code) in [("\u{3}", UInt16(76)), ("/", 75), ("-", 78)] {
            #expect(try !press(key, typing: key, keyCode: code, with: [.control, .numericPad]))
            #expect(!sent.text.contains("\u{3}") && !sent.text.contains("\u{1F}"))
        }
    }

    @Test func typingHidesThePointer() throws {
        var hidden = 0
        session.view.hidePointer = { hidden += 1 }
        try press("a", typing: "a", with: [])
        try press("c", typing: "\u{3}", with: .control)
        #expect(hidden == 2)
        try press("c", typing: "c", with: .command)
        #expect(hidden == 2, "The pointer may be needed after a shortcut")
        window.makeFirstResponder(nil)
        try press("a", typing: "a", with: [])
        #expect(hidden == 2, "Something else has the keyboard")
    }

    /// The Mac's settings can give any shortcut to a menu item.
    @Test func menuItemsComeFirst() throws {
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "Own", action: #selector(SentBytes.choose), keyEquivalent: "c")
        item.keyEquivalentModifierMask = .control
        item.target = sent
        session.view.isTakenByMenu = { menu.performKeyEquivalent(with: $0) }
        session.view.feed(text: "text")
        session.view.selectAll()
        #expect(try press("c", typing: "\u{3}", with: .control))
        #expect(sent.choices == 1 && sent.bytes.isEmpty && session.view.selection.active)
    }

    /// Sends a key on the way that NSApplication takes. Returns whether someone
    /// took it before it became ordinary typing.
    @discardableResult
    private func press(_ key: String, typing character: String, keyCode: UInt16 = 0, with modifiers: NSEvent.ModifierFlags) throws -> Bool {
        sent.bytes = []
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode))
        let monitored = try #require(monitor?(event))
        if window.performKeyEquivalent(with: monitored) { return true }
        window.sendEvent(monitored)
        return false
    }
}

@MainActor private final class MenuKeys: NSResponder {
    var count = 0
    override func contextMenuKeyDown(_ event: NSEvent) { count += 1 }
}

@MainActor private final class SentBytes: NSObject, @MainActor TerminalViewDelegate {
    var bytes: [UInt8] = []
    var text: String { String(decoding: bytes, as: UTF8.self) }
    var choices = 0
    @objc func choose() { choices += 1 }
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) { bytes.append(contentsOf: data) }
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}
