import AppKit
import SwiftTerm
import SwiftUI
import Testing
@testable import Drum

@Suite(.serialized) @MainActor
struct TerminalSearchTests {
    /// Every 25th line is a needle, and the screen shows the last few lines.
    private func session(lines: Int = 100) -> TerminalSession {
        let session = TerminalSession { _, _ in }
        for line in 0..<lines { output(line % 25 == 0 ? "Needle \(line)\r\n" : "hay \(line)\r\n", to: session) }
        return session
    }

    private func output(_ text: String, to session: TerminalSession) {
        session.view.dataReceived(slice: Array(text.utf8)[...])
    }

    private func isInView(_ row: Int, _ view: DrumTerminalView) -> Bool {
        let top = view.getTerminal().buffer.yDisp
        return (top..<top + view.getTerminal().rows).contains(row)
    }

    private func place(_ view: DrumTerminalView) -> (first: Position, last: Position) { view.keeper.range }

    @Test func latestMatchComesFirstAndSearchMovesBothWays() {
        let session = session()
        let (view, search) = (session.view, session.search)
        search.present()
        #expect(search.status.isEmpty)
        for typed in ["n", "ne", "needle"] { search.term = typed }
        #expect(search.status == "4 of 4", "The latest output is the likeliest target")
        #expect(view.getSelection() == "Needle", "In any case")
        #expect(isInView(place(view).first.row, view), "An offscreen match is scrolled into view")
        search.findOlder()
        #expect(search.status == "3 of 4")
        search.term = "needle 5"
        #expect(search.status == "1 of 1" && view.getSelection() == "Needle 5", "More typing goes on from there")
        search.term = "needle"
        search.findNewer()
        #expect(search.status == "4 of 4")
        search.findNewer()
        #expect(search.status == "1 of 4", "It wraps around")
        search.findOlder()
        #expect(search.status == "4 of 4")
        search.term = "absent"
        #expect(search.status == "No matches" && view.getSelection() == nil)
        search.findOlder()
        #expect(search.status == "No matches")
        search.term = ""
        search.findNewer()
        #expect(search.status.isEmpty && view.getSelection() == nil)
    }

    /// A running log must not send the search back to the latest line, whether
    /// the match was on the screen or far above it.
    @Test(arguments: [0, 3]) func newOutputKeepsThePlace(older: Int) {
        let session = session(lines: 705) // More than the scrollback holds.
        let (view, search) = (session.view, session.search)
        search.present()
        search.term = "needle"
        for _ in 0..<older { search.findOlder() }
        let row = place(view).first.row
        for number in 0..<60 { output("log \(number)\r\n", to: session) }
        #expect(view.getSelection() == "Needle" && place(view).first.row == row - 60)
        search.findOlder()
        #expect(place(view).first.row == row - 60 - 25, "It goes on from there")
        #expect(isInView(row - 60 - 25, view))
    }

    @Test func theCountFollowsTheText() async throws {
        let session = session()
        let search = session.search
        search.present()
        search.term = "needle"
        output("needle\r\n", to: session)
        #expect(try await waitUntil { search.status == "4 of 5" })
        session.view.selection.setSelection(start: Position(col: 0, row: 1), end: Position(col: 3, row: 1))
        #expect(try await waitUntil { search.status == "5 matches" }, "The user selected something else")
        session.clearToStart()
        #expect(try await waitUntil { search.status == "No matches" })
        output("needle", to: session)
        #expect(try await waitUntil { search.status == "1 match" })
    }

    @Test func aFullScreenProgramIsSearchedOnItsScreen() {
        let session = session()
        let (view, search) = (session.view, session.search)
        search.present()
        search.term = "needle"
        output("\u{1B}[?1049h\u{1B}[Hneedle in a program, another needle", to: session)
        #expect(view.getSelection() == nil)
        search.findOlder()
        #expect(search.status == "2 of 2" && view.getSelection() == "needle" && place(view).first == Position(col: 29, row: 0))
        output("\u{1B}[?1049l", to: session)
        #expect(view.getSelection() == nil)
        search.findOlder()
        #expect(search.status == "4 of 4" && view.getSelection() == "Needle")
    }

    @Test func matchesAreTheSameInBothDirections() {
        let session = session(lines: 1)
        let (view, search) = (session.view, session.search)
        output("banana, Banana\r\n", to: session)
        search.present()
        search.term = "ana"
        for status in ["2 of 2", "1 of 2", "2 of 2"] {
            #expect(search.status == status && place(view).first.col == (status == "2 of 2" ? 9 : 1))
            search.findOlder()
        }
    }

    /// Of an endless line only the last part is still there, and none of its
    /// rows is the first one.
    @Test func aLineLongerThanTheScrollbackIsSearched() {
        let session = session(lines: 1)
        let (view, search) = (session.view, session.search)
        let columns = view.getTerminal().cols
        output(String(repeating: "x", count: columns * 700) + "needle" + String(repeating: "x", count: columns * 40), to: session)
        search.present()
        search.term = "needle"
        #expect(search.status == "1 of 1" && view.getSelection() == "needle")
        #expect(isInView(place(view).first.row, view))
    }

    /// Up to the last cell of a row: alone on it or not, at the very end of
    /// the text or not, and across two rows.
    @Test(arguments: [("a", 6), ("", 0), ("a", -4), ("界", 6)]) func matchesUpToTheRightEdgeAreSelectedWhole(filler: String, room: Int) {
        let session = session(lines: 30)
        let (view, search) = (session.view, session.search)
        let columns = view.getTerminal().cols
        let word = room == 0 ? String(repeating: "w", count: columns) : room > 0 ? "corner" : "corner" + String(repeating: "w", count: columns - 4)
        let before = max(0, columns - (room > 0 ? 6 : 2))
        output(String(repeating: filler, count: filler == "界" ? before / 2 : before) + word, to: session)
        search.present()
        search.term = word
        #expect(view.getSelection() == word && search.status == "1 of 1")
        output("\r\nnext", to: session)
        #expect(view.getSelection() == word, "It is still there after more output")
        search.findOlder()
        #expect(view.getSelection() == word, "Now there is a row below it")
    }

    @Test func wideAndCombinedCharactersAreSelectedWhole() {
        let session = session(lines: 1)
        let (view, search) = (session.view, session.search)
        output("界面 cafe\u{301} 😀 end\r\n", to: session)
        search.present()
        for (term, start, end) in [("面", 2, 4), ("界面", 0, 4), ("CAFÉ", 5, 9), ("😀", 10, 12), ("end", 13, 16), ("é 😀 e", 8, 14)] {
            search.term = term
            #expect(search.status == "1 of 1", "\(term)")
            #expect(place(view).first.col == start && place(view).last.col == end, "\(term): \(place(view))")
        }
        // One cell holds all of a joined emoji, so a part of it cannot be selected.
        output("💻 👩\u{200D}💻\r\n", to: session)
        search.term = "💻"
        #expect(search.status == "1 of 1")
        search.term = "👩\u{200D}💻"
        #expect(search.status == "1 of 1" && view.getSelection() == "👩\u{200D}💻")
        output("👩\u{200D}💻💻💻\r\n", to: session)
        search.term = "💻💻"
        #expect(search.status == "1 of 1" && place(view).first.col == 2)
    }

    /// A tab leaves cells that nobody has printed on. They look like blanks.
    @Test func whatIsFoundIsCopied() {
        let session = session(lines: 1)
        output("A\tB\r\n", to: session)
        session.search.present()
        for term in ["A ", " B", " "] {
            session.search.term = term
            #expect(session.view.keeper.text == term && session.view.keeper.hasText, "\(term.debugDescription)")
        }
        // In the middle of a picture, it may be something that never shows.
        output("\u{1B}[?2026h\r\nTEMP", to: session)
        session.search.term = "TEMP"
        output("\u{1B}[4DDONE", to: session)
        #expect(session.view.keeper.text == nil && !session.view.keeper.hasText)
    }

    @Test func onlyTextOnTheGridIsFound() {
        let session = session(lines: 1)
        let (terminal, search) = (session.view.getTerminal(), session.search)
        search.present()
        // Blanks up to the cursor are not text.
        output("A\u{1B}[10G", to: session)
        search.term = "A "
        #expect(search.status == "No matches")
        // The other screen is not wrapped again. Its lines keep what a narrower window cuts off.
        output("\u{1B}[?1049h\u{1B}[H" + String(repeating: ".", count: 40) + "needle", to: session)
        search.term = "needle"
        #expect(search.status == "1 of 1")
        terminal.resize(cols: 43, rows: terminal.rows)
        search.findOlder()
        #expect(search.status == "No matches")
        search.term = "nee"
        #expect(search.status == "1 of 1" && session.view.getSelection() == "nee")
        // The program draws again after that, and then a line can run on.
        terminal.resize(cols: 60, rows: terminal.rows)
        output("\u{1B}[2J\u{1B}[HA\r\n" + String(repeating: ".", count: 39) + "A" + String(repeating: "x", count: 20), to: session)
        terminal.resize(cols: 40, rows: terminal.rows)
        output("\u{1B}[2H" + String(repeating: ".", count: 39) + "AB", to: session)
        for (term, status) in [("AB", "1 of 1"), ("A ", "No matches"), ("Ax", "No matches"), ("A", "2 of 2"), ("B", "1 of 1")] {
            search.term = term
            #expect(search.status == status, "\(term)")
        }
    }

    @Test func theCountFollowsTheWindow() async throws {
        let session = session(lines: 1)
        let (view, search) = (session.view, session.search)
        output("\u{1B}[?1049h\u{1B}[H" + String(repeating: ".", count: view.getTerminal().cols * 3 / 4) + "needle", to: session)
        search.present()
        view.setFrameSize(NSSize(width: view.frame.width / 2, height: view.frame.height))
        search.term = "needle"
        #expect(search.status == "No matches")
        try await Task.sleep(for: .seconds(1)) // The output does not count any more.
        view.setFrameSize(NSSize(width: view.frame.width * 2, height: view.frame.height))
        #expect(try await waitUntil { search.status == "1 match" })
    }

    /// Find leaves alone what the user selected.
    @Test func onlyTheMatchBelongsToTheSearch() {
        let session = session()
        let (view, search) = (session.view, session.search)
        let terminal = view.getTerminal()
        func selectTwoLines(from row: Int) {
            view.selection.selectNone()
            view.selection.setSelection(start: Position(col: 3, row: row + 1), end: Position(col: 0, row: row))
        }
        selectTwoLines(from: terminal.buffer.yDisp)
        search.present()
        output("more\r\nmore\r\nmore\r\n", to: session)
        #expect(terminal.bufferLine(atRow: terminal.buffer.yDisp + terminal.rows) == nil, "The output goes on")
        search.findOlder()
        #expect(view.selection.active, "Return in an empty field")
        search.term = "needle"
        selectTwoLines(from: 10)
        search.term = ""
        #expect(view.selection.active)
        search.term = "absent"
        #expect(view.selection.active && search.status == "No matches")
        // From a selection of several lines it goes on from either end.
        search.term = "needle"
        search.dismiss()
        output("needle\r\n", to: session)
        selectTwoLines(from: 25)
        search.present()
        #expect(search.status == "5 matches", "Counted again, and the selection stays")
        search.findNewer()
        #expect(search.status == "3 of 5" && place(view).first.row == 50)
        selectTwoLines(from: 25)
        search.findOlder()
        #expect(search.status == "1 of 5")
    }

    @Test func findLooksForWhatWasSelected() {
        let session = session(lines: 1)
        output("ALPHA\r\nBRAVO", to: session)
        session.view.selection.setSelection(start: Position(col: 0, row: 1), end: Position(col: 5, row: 1))
        output("\u{1B}[2HDELTA", to: session)
        session.search.present()
        #expect(session.search.term == "ALPHA")
    }

    /// The whole match has to be on the screen, and not under the bar.
    @Test func aMatchCanBeRead() async throws {
        let session = session(lines: 0)
        let (view, search) = (session.view, session.search)
        let terminal = view.getTerminal()
        let (columns, rows) = (terminal.cols, terminal.rows)
        output(String(repeating: "top\r\n", count: rows * 2) + String(repeating: ".", count: columns - 1) + "needle\r\n" + String(repeating: "end\r\n", count: rows * 2), to: session)
        search.present()
        view.scrollTo(row: rows + 1) // Its first letter is in the last line.
        search.term = "needle"
        #expect(isInView(place(view).first.row, view) && isInView(place(view).last.row, view) && place(view).first.row == rows * 2)
        #expect(!search.isAtBottom)
        output(String(repeating: "more\r\n", count: rows * 3), to: session)
        #expect(isInView(place(view).first.row, view))
        view.scrollTo(row: place(view).first.row - 1)
        search.findOlder()
        #expect(search.isAtBottom, "The bar makes way")
        view.scrollTo(row: place(view).last.row + 1)
        search.countAgainSoon()
        #expect(try await waitUntil { !search.isAtBottom }, "Until the match is out of sight")
        search.term = "more"
        #expect(!search.isAtBottom)
        // There may be no room below either, or just enough under the last line.
        let (size, font) = (view.frame.size, view.font)
        view.setAppearanceFont(.monospacedSystemFont(ofSize: 26, weight: .regular))
        for (room, makesWay) in [(CGFloat(34), true), (33, false)] {
            view.setFrameSize(NSSize(width: size.width, height: view.rowHeight * 2 + room))
            output("\u{1B}c" + String(repeating: ".", count: terminal.cols - 1) + "needle", to: session)
            search.term = "needle"
            search.findOlder()
            #expect(place(view).last.row == 1 && search.isAtBottom == makesWay)
        }
        view.setAppearanceFont(font)
        view.setFrameSize(size)
        // SwiftTerm draws a cell more for a forward selection up to here.
        output("\u{1B}c" + String(repeating: ".", count: columns - 2) + "XY", to: session)
        search.term = "X"
        #expect(view.getSelection() == "X" && view.selection.start == Position(col: columns - 1, row: 0) && view.selection.end.col == columns - 2)
    }

    @Test func findStartsFromAOneLineSelectionOrTheLatestOutput() {
        let session = session()
        let (view, search) = (session.view, session.search)
        search.term = "hay"
        view.selectAll(nil)
        let all = view.getSelection()
        search.present()
        #expect(search.term == "hay" && view.getSelection() == all, "Several selected lines are not a search term")
        view.selection.setSelection(start: Position(col: 0, row: 25), end: Position(col: 6, row: 25))
        search.present()
        #expect(search.term == "Needle" && search.status == "2 of 4" && place(view).first.row == 25, "It stays where the user is")
        search.dismiss()
        #expect(view.getSelection() == "Needle", "Ready to copy")
        view.selection.selectNone()
        output("needle again\r\n", to: session)
        search.present()
        #expect(search.status == "5 of 5", "Opening the bar again finds what came since")
        search.term = ""
        search.dismiss()
        search.present()
        #expect(search.term.isEmpty && search.status.isEmpty, "An erased term stays erased")
    }

    /// The real view: the bar takes typing, and closing it gives typing back
    /// to the terminal with the match still selected.
    @Test func hostedBarTakesAndReturnsFocus() async throws {
        let suite = "drum.search.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.terminal.shutdown() // No login shell in tests.
        let (view, search) = (state.terminal.view, state.terminal.search)
        // SwiftUI handles keys only in a focused window. A panel can have focus
        // without bringing the app forward.
        let window = NSPanel(contentRect: CGRect(x: 100, y: 100, width: 720, height: 360),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: RootView().environment(state))
        defer { state.terminal.mirror.stop(); window.contentView = nil; window.close() }
        window.makeKeyAndOrderFront(nil)
        #expect(try await waitUntil { view.window === window && window.firstResponder === view })
        view.feed(text: "find me here\r\nand me again\r\nand me")
        search.present()
        #expect(try await waitUntil { window.firstResponder is NSTextView }, "Typing goes to the find field")
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("me", replacementRange: editor.selectedRange())
        #expect(try await waitUntil { search.term == "me" && search.status == "3 of 3" })
        func press(_ key: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
            window.makeKey() // Another suite's window may have taken it.
            window.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode)))
        }
        try press("\r", 36)
        #expect(try await waitUntil { search.status == "2 of 3" }, "Return looks further back")
        try press("\r", 36, .shift)
        #expect(try await waitUntil { search.status == "3 of 3" }, "Shift-Return looks ahead")
        #expect(window.firstResponder is NSTextView, "Typing can go on in the find field")
        // An input method uses Return to accept what it is composing.
        editor.setMarkedText("me", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 2))
        #expect(editor.hasMarkedText())
        for key in [KeyEquivalent.return, .escape] { #expect(!search.handle(key, shift: false, composing: true)) }
        try press("\r", 36)
        #expect(search.status == "3 of 3" && search.isPresented)
        #expect(!editor.hasMarkedText(), "The field itself got the key")
        try press("\u{1B}", 53)
        #expect(try await waitUntil { window.firstResponder === view && !search.isPresented }, "Escape closes the bar")
        #expect(view.getSelection() == "me")
    }

    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }
}
