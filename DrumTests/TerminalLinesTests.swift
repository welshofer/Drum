import AppKit
import SwiftTerm
import Testing
@testable import Drum

/// What Copy, Find and VoiceOver take for a line.
@Suite(.serialized) @MainActor
final class TerminalLinesTests {
    private let session = TerminalSession { _, _ in }
    private var view: DrumTerminalView { session.view }
    private var terminal: Terminal { view.getTerminal() }

    init() { session.search.present() }
    isolated deinit { session.shutdown() }

    private func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }

    /// All that can be copied. VoiceOver reads the same, and the blank lines below.
    private func everything() -> String? {
        view.selectAll()
        defer { view.selection.selectNone() }
        let read = view.accessibilityValue() as? String
        #expect(read?.trimmingCharacters(in: .newlines) == view.keeper.text)
        return view.keeper.text
    }

    /// How many there are. The last one is selected then.
    private func matches(_ term: String) -> Int {
        session.search.term = "" // Or the same term would not be looked for again.
        session.search.term = term
        let selected = view.keeper.text
        view.selection.selectNone()
        #expect(selected == nil || selected == term)
        return selected == nil ? 0 : session.search.status.split(separator: " ").last.flatMap { Int($0) } ?? 0
    }

    /// Vim, tmux and others go to a row, write there and erase the rest.
    @Test(arguments: ["", "\u{1B}[?1049h"]) func linesStayApartWhereTextOnceRanOn(screen: String) {
        output(screen + String(repeating: "x", count: terminal.cols * 5))
        #expect(everything()?.contains("\n") == false)
        let lines = ["row 1", "row 2", "row 3", "界 row 4", String(repeating: "x", count: terminal.cols)]
        output((0..<4).map { "\u{1B}[\($0 + 1)H\(lines[$0])\u{1B}[K" }.joined())
        #expect(everything() == lines.joined(separator: "\n"))
        #expect(matches("1row") == 0 && matches("row") == 4)
        view.selection.setSelection(start: Position(col: 4, row: 0), end: Position(col: 3, row: 2))
        #expect(view.keeper.text == "1\nrow 2\nrow")
        // The same again without the old marks.
        output("\u{1B}[H\u{1B}[2J" + lines.joined(separator: "\r\n"))
        #expect(!view.keeper.look() && view.selection.active && view.keeper.text == "1\nrow 2\nrow")
    }

    /// What is written beside a selection, or changes only marks, is not in it.
    @Test func theSelectionStaysAsItLooks() {
        // The first line is in the history, so Drum has to look again for its text.
        output("cmd" + String(repeating: "\r\n", count: terminal.rows))
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 3, row: 1))
        output("\u{1B}[1;11Htext")
        #expect(!view.keeper.look() && view.selection.active && view.keeper.text == "cmd")
        // Blanks at the end of a line, printed or not.
        output("\u{1B}cone   \r\ntwo")
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 3, row: 1))
        output("\u{1B}[Hone\u{1B}[K")
        #expect(!view.keeper.look() && view.selection.active)
        // A blank row that a line once ran on into.
        let full = String(repeating: "x", count: terminal.cols)
        output("\u{1B}c\(full)B\u{1B}[2H\u{1B}[K")
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 3, row: 1))
        output("\u{1B}[J")
        #expect(!view.keeper.look() && view.selection.active && view.keeper.text == full)
        // But a line break that a program puts in between is something else.
        output("\u{1B}c\(full) " + String(repeating: "\r\n", count: terminal.rows - 1))
        view.selection.setSelection(start: Position(col: 3, row: 0), end: Position(col: 1, row: 1))
        #expect(view.keeper.text == full.dropFirst(3) + " ")
        output("\u{1B}[H\u{1B}[J ")
        #expect(view.keeper.text == nil && view.keeper.look())
        // And so is a blank in the second half of a wide character. It does not show, but Copy would take it.
        let name = full.dropLast(2) + "界.txt"
        output("\u{1B}ccmd" + String(repeating: "\r\n", count: terminal.rows) + "\u{1B}[H" + name)
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 4, row: 2))
        #expect(view.keeper.text == "cmd\n" + name)
        output("\u{1B}[1;\(terminal.cols)H ")
        #expect(view.keeper.text == nil && view.keeper.look())
    }

    @Test func blankLinesCountBetweenOthers() {
        output("one\r\n\r\n\r\ntwo\r\n\r\n")
        #expect(everything() == "one\n\n\ntwo")
    }

    @Test func textThatRunsOnStaysTogether() {
        let dots = String(repeating: ".", count: terminal.cols - 1)
        for text in [dots + "ab", dots + " b", dots + "界b", dots.dropLast() + "界b", dots.dropLast() + "e\u{301}xb"] {
            output("\u{1B}c" + text)
            #expect(everything() == text && matches(String(text.suffix(2))) == 1)
        }
        // Half of a wide character is blank or gone, but it still shows as a whole.
        output("\u{1B}c" + dots.dropLast() + "界b\u{1B}[1;\(terminal.cols)H\u{1B}[K")
        #expect(everything() == dots.dropLast() + "界b")
        output("\u{1B}[1;\(terminal.cols - 1)Hx")
        #expect(everything() == dots.dropLast() + "x\nb")
    }

    /// Only full-screen programs' lines are not wrapped again.
    @Test func whatANarrowerWindowHasCutOffIsGone() {
        let long = String(repeating: "one two ", count: 6) + "end"
        output("\u{1B}[?1049h\(long)\r\n界界界界界界界\r\nend")
        #expect(everything() == "\(long)\n界界界界界界界\nend")
        terminal.resize(cols: 13, rows: terminal.rows)
        #expect(everything() == "one two one t\n界界界界界界界\nend")
        // The program draws again, and a line runs on. What was cut off is still there.
        output("\u{1B}[Hone two one two\u{1B}[K\r\nend\u{1B}[K")
        #expect(everything() == "one two one two\nend" && matches("one two") == 2)
        output("\u{1B}[Hshort\u{1B}[K")
        #expect(everything() == "short\nwo\nend")
        output("\u{1B}[Hx界界界界界界two\u{1B}[K")
        #expect(everything() == "x界界界界界界two\nend")
    }

    /// SwiftTerm makes room for 25 lines at first, also in a lower window.
    @Test func whatAFullScreenProgramHasScrolledAwayIsGone() {
        func lines(_ numbers: ClosedRange<Int>) -> String { numbers.map { "line \($0)." }.joined(separator: "\r\n") }
        for start in ["", "\u{1B}[?1049l", "\u{1B}c"] {
            for rows in [18, 11, 30, 18] {
                terminal.resize(cols: terminal.cols, rows: rows)
                output("\(start)\u{1B}[?1049h\u{1B}[H\u{1B}[2J" + lines(1...40))
                #expect(everything() == lines(40 - rows + 1...40).replacingOccurrences(of: "\r", with: ""), "\(rows) rows")
                #expect(matches("line \(40 - rows).") == 0 && matches("line \(40 - rows + 1).") == 1)
                view.scroll(toPosition: 0)
                #expect(terminal.buffer.yDisp == 0 && terminal.bufferLine(atRow: rows) == nil)
            }
        }
    }
}
