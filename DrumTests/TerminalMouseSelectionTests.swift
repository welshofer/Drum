import AppKit
import SwiftTerm
import Testing
@testable import Drum

/// SwiftTerm draws a selection that the mouse made up to the last column, so
/// everything else has to go that far as well.
@Suite(.serialized) @MainActor
final class TerminalMouseSelectionTests {
    private let session = TerminalSession { _, _ in }
    private var view: DrumTerminalView { session.view }
    private var text: String? { view.keeper.text }
    private let full: String, long: String, columns: Int
    /// If Drum is busy, the button can be up again before Drum hears of any of it.
    private var hearsLate = false

    init() {
        columns = session.view.getTerminal().cols
        full = String((0..<columns).map { Character("\($0 % 10)") })
        long = String((0..<columns * 5 / 2).map { Character("\($0 % 7)") })
        // Row 0, row 1, rows 2 to 4, and row 5.
        output("\(full)\r\nshort\r\n\(long)\r\nlast")
    }

    isolated deinit { session.shutdown() }

    private func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
    /// All but the first line move up by one.
    private let scroll = "\u{1B}[2;20r\u{1B}[20;1H\n"

    private func mouse(_ type: NSEvent.EventType, _ row: Int, _ column: Int, clicks: Int = 1, with modifiers: NSEvent.ModifierFlags = []) throws {
        let point = NSPoint(x: (CGFloat(column) + 0.5) * view.caretFrame.width, y: view.bounds.height - (CGFloat(row) + 0.5) * view.rowHeight)
        let event = try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: modifiers, timestamp: 0,
                                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        view.keeper.isMouseDown = { [hearsLate] in !hearsLate && type != .leftMouseUp }
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        default: view.mouseUp(with: event)
        }
    }

    /// The columns whose picture the selection changes. Ends the selection.
    private func highlighted(row: Int) throws -> [Int] {
        func picture() throws -> CGImage {
            let area = CGRect(x: 0, y: view.bounds.height - CGFloat(row + 1) * view.rowHeight, width: view.bounds.width, height: view.rowHeight)
            let picture = try #require(view.bitmapImageRepForCachingDisplay(in: area))
            view.cacheDisplay(in: area, to: picture)
            return try #require(picture.cgImage)
        }
        let on = try picture()
        view.selection.selectNone()
        let off = try picture()
        let (a, b) = (CapturePixels.rgba(on), CapturePixels.rgba(off))
        let cell = view.caretFrame.width * CGFloat(on.width) / view.bounds.width
        return (0..<columns).filter { column in
            let x = Int((CGFloat(column) + 0.5) * cell), offset = (on.height / 2 * on.width + x) * 4
            return a[offset..<offset + 4] != b[offset..<offset + 4]
        }
    }

    /// Presses at one place, moves over others and lets go. Returns what was
    /// selected at each of them.
    @discardableResult
    private func select(clicks: Int = 1, from start: (Int, Int), over places: (Int, Int)...) throws -> [String?] {
        try mouse(.leftMouseDown, start.0, start.1, clicks: clicks)
        // A hand is never quite still.
        let texts = try ([start] + places).map { place in
            try mouse(.leftMouseDragged, place.0, place.1, clicks: clicks)
            return text
        }
        try mouse(.leftMouseUp, places.last?.0 ?? start.0, places.last?.1 ?? start.1, clicks: clicks)
        return texts
    }

    /// The first move can be long, if the mouse is quick or Drum busy.
    @Test func aDragStartsWhereTheMouseWasPressed() throws {
        for (row, column, copied) in [(0, 7, "3456"), (1, 2, full.dropFirst(3) + "\nsh"), (0, 1, "12")] {
            try mouse(.leftMouseDown, 0, 3)
            #expect(!view.selection.active, "A click alone selects nothing")
            try mouse(.leftMouseDragged, row, column)
            #expect(text == copied)
            try mouse(.leftMouseUp, row, column)
        }
        // With Shift it goes on from the selection, and not from the press.
        try select(from: (0, 3), over: (0, 7))
        try mouse(.leftMouseDown, 1, 1, with: .shift)
        try mouse(.leftMouseDragged, 1, 3, with: .shift)
        #expect(text == full.dropFirst(3) + "\nsho")
        try mouse(.leftMouseUp, 1, 3, with: .shift)
    }

    /// It can begin or cease to read the mouse between the press and the first
    /// move, and someone can press or let go of Shift, which is for Drum.
    @Test(arguments: [("h", "h", false, false), ("l", "h", false, false), ("h", "l", false, false), ("h", "h", true, true), ("h", "h", true, false), ("h", "h", false, true), ("l", "h", false, true)])
    func aProgramThatReadsTheMouseOnlyGetsWhatHappens(before: String, after: String, shiftAtPress: Bool, shiftLater: Bool) throws {
        let sent = SentKeys()
        view.terminalDelegate = sent
        output("\u{1B}[?1006h\u{1B}[?1002\(before)")
        try mouse(.leftMouseDown, 0, 3, with: shiftAtPress ? .shift : [])
        output("\u{1B}[?1002\(after)")
        for (type, column) in [(NSEvent.EventType.leftMouseDragged, 7), (.leftMouseDragged, 9), (.leftMouseUp, 9)] { try mouse(type, 0, column, with: shiftLater ? .shift : []) }
        let (getsPress, getsMoves) = (before == "h" && !shiftAtPress, after == "h" && !shiftLater)
        #expect(sent.text == (getsPress ? "\u{1B}[<0;4;1M" : "") + (getsMoves ? "\u{1B}[<32;8;1M\u{1B}[<32;10;1M\u{1B}[<0;10;1m" : ""))
        #expect(text == (getsMoves ? nil : shiftAtPress ? "345678" : "78"))
    }

    @Test(arguments: [(1, true), (3, true), (3, false)]) func aDragThatHasLostItsTextDoesNotGoBackToThePress(clicks: Int, hasMoved: Bool) throws {
        try mouse(.leftMouseDown, 0, 3, clicks: clicks)
        if hasMoved { try mouse(.leftMouseDragged, 2, 7, clicks: clicks) }
        #expect(view.selection.active)
        output("\u{1B}[?1049h\u{1B}[H\(long)")
        #expect(!view.selection.active)
        try mouse(.leftMouseDragged, 1, 4, clicks: clicks)
        try mouse(.leftMouseDragged, 1, 6, clicks: clicks)
        #expect(text == String(long.dropFirst(columns + 4).prefix(2)))
        try mouse(.leftMouseUp, 1, 6, clicks: clicks)
    }

    @Test func draggingTakesTheLastColumn() throws {
        let end = String(full.dropFirst(90)), edge = columns - 1
        #expect(try select(from: (0, 90), over: (0, edge), (1, edge), (0, edge - 1)).dropFirst() == [end, end + "\nshort", String(end.dropLast(2))])
        #expect(try select(from: (2, 90), over: (3, edge)).last == String(long.prefix(columns * 2).dropFirst(90)))
        // To the left, the cell where it began is not drawn, but on a row further up it is.
        #expect(try select(from: (0, edge)) == [""] && !view.keeper.hasText)
        #expect(try select(from: (0, edge), over: (0, 90)).last == String(end.dropLast()))
        #expect(try select(from: (3, edge), over: (2, 90)).last == String(long.prefix(columns * 2).dropFirst(90)))
        // However the mouse got there, only where it began and where it is count.
        let row = long.dropFirst(columns).prefix(columns)
        #expect(try select(from: (3, edge), over: (2, 90), (3, edge), (3, 90), (4, 1)).dropFirst(2)
                == ["", String(row.dropFirst(90).dropLast()), String(long.dropFirst(columns * 2 - 1).prefix(2))])
        // Shift goes on from there, too.
        try mouse(.leftMouseDown, 2, 5, with: .shift)
        #expect(text == String(long.prefix(columns * 2 + 1).dropFirst(5)))
        try mouse(.leftMouseUp, 2, 5, with: .shift)
    }

    @Test func whatIsHighlightedIsCopied() throws {
        output("\r\n" + String(repeating: ",", count: columns - 5) + "word/")
        for (clicks, start, end, copied) in [(1, 90, columns - 1, "word/"), (1, columns - 1, 90, "word"), (2, columns - 3, columns - 3, "word"), (3, 4, 4, "word/")] {
            try select(clicks: clicks, from: (6, start), over: (6, end))
            #expect(text?.hasSuffix(copied) == true)
            let count = try #require(text?.count), last = columns - (copied == "word" ? 1 : 0)
            #expect(try highlighted(row: 6) == Array(last - count..<last), "\(clicks) clicks, from \(start)")
        }
    }

    @Test(arguments: [false, true]) func aTripleClickTakesTheWholeLine(hearsLate: Bool) throws {
        self.hearsLate = hearsLate
        for (row, line) in [(0, full), (1, "short"), (2, long), (3, long), (4, long), (5, "last")] {
            #expect(try select(clicks: 3, from: (row, 3), over: (row, 4)) == [line, line], "\(row)")
            #expect(view.accessibilitySelectedText() == line)
        }
        #expect(try select(clicks: 3, from: (3, 3), over: (1, 3), (3, 9), (5, 3), (4, 0)) == [long, "short\n\(long)", long, "\(long)\nlast", long])
    }

    @Test(arguments: [false, true]) func shiftGoesOnByLinesAfterATripleClick(hearsLate: Bool) throws {
        self.hearsLate = hearsLate
        try select(clicks: 3, from: (3, 3))
        for (row, lines) in [(5, "\(long)\nlast"), (1, "short\n\(long)"), (0, "\(full)\nshort\n\(long)"), (4, long), (5, "\(long)\nlast")] {
            try mouse(.leftMouseDown, row, 2, with: .shift)
            #expect(text == lines, "\(row)")
            try mouse(.leftMouseUp, row, 2, with: .shift)
        }
    }

    /// At the edge, SwiftTerm goes on without another event.
    @Test(arguments: [false, true]) func aRestingMouseGoesOnByLines(hearsLate: Bool) throws {
        self.hearsLate = hearsLate
        func rest(_ row: Int, _ column: Int) { view.selection.dragExtend(bufferPosition: Position(col: column, row: row)) }
        try mouse(.leftMouseDown, 3, 3, clicks: 3)
        for (row, lines) in [(5, "\(long)\nlast"), (1, "short\n\(long)")] {
            rest(row, 2)
            #expect(text == lines, "\(row)")
        }
        // Nobody selects what a program writes there meanwhile.
        output("\u{1B}[2Hother")
        rest(1, 2)
        #expect(text == "short\n\(long)")
        try mouse(.leftMouseUp, 1, 2, clicks: 3)
        // From the first line to the last column is not everything yet.
        output("\u{1B}c\(long)")
        try mouse(.leftMouseDown, 0, 3, clicks: 3)
        rest(0, columns - 1)
        #expect(text == long)
        try mouse(.leftMouseUp, 0, columns - 1, clicks: 3)
    }

    /// The button can still be down, or its release missing, as when a dialog came up.
    @Test(arguments: [false, true]) func selectAllTakesEverythingAlsoDuringAClick(hearsLate: Bool) throws {
        self.hearsLate = hearsLate
        for clicks in 1...3 {
            try select(clicks: clicks, from: (5, 0), over: (5, 2))
            try mouse(.leftMouseDown, 0, 0, with: .shift)
            view.selectAll()
            #expect(text == "\(full)\nshort\n\(long)\nlast", "\(clicks) clicks")
        }
    }

    /// A double-click comes before it, and can have taken as many columns.
    @Test func threeClicksInARowTakeTheLine() throws {
        let line = String(repeating: "x", count: columns - 1) + ",tail"
        output("\r\n" + line)
        for (clicks, copied) in [(1, ""), (2, String(line.prefix(columns - 1))), (3, line)] {
            try mouse(.leftMouseDown, 6, 3, clicks: clicks)
            #expect((text ?? "") == copied)
            try mouse(.leftMouseUp, 6, 3, clicks: clicks)
        }
    }

    @Test func shiftKeepsTheLastColumn() throws {
        try select(from: (0, columns - 4), over: (0, columns - 1))
        #expect(text == String(full.suffix(4)))
        for column in [columns - 6, columns - 9] {
            try mouse(.leftMouseDown, 0, column, with: .shift)
            #expect(text == String(full.dropFirst(column)))
            try mouse(.leftMouseUp, 0, column, with: .shift)
        }
    }

    @Test func shiftGoesOnFromWhereAWordBegan() throws {
        output("\r\n\u{1B}[\(columns - 11)Gone two end/")
        #expect(try select(clicks: 2, from: (6, columns - 11), over: (6, columns - 3)).last == "one two end")
        try mouse(.leftMouseDown, 6, columns - 7, with: .shift)
        #expect(text == "one two")
        try mouse(.leftMouseUp, 6, columns - 7, with: .shift)
        // To the left, the word itself stays in.
        try select(clicks: 2, from: (6, columns - 3))
        try mouse(.leftMouseDown, 6, columns - 7, with: .shift)
        #expect(text == "two end")
        try mouse(.leftMouseUp, 6, columns - 7, with: .shift)
    }

    @Test func nothingElseTakesWholeLinesAfterATripleClick() throws {
        try select(clicks: 3, from: (3, 3))
        #expect(try select(from: (3, 3), over: (3, 6)) == ["", String(long.dropFirst(columns + 3).prefix(3))])
        try select(clicks: 3, from: (3, 3))
        session.search.present()
        session.search.term = String(long.suffix(9))
        #expect(text == String(long.suffix(9)))
    }

    /// A word or a match can end just before the last column.
    @Test func wordsAndMatchesStayExact() throws {
        output("\r\n" + String(repeating: ",", count: columns - 5) + "word/" + String(repeating: ",", count: columns - 1) + String(repeating: "x", count: columns * 2))
        #expect(try select(clicks: 2, from: (6, columns - 3)) == ["word"])
        let search = session.search
        search.present()
        search.term = String(repeating: "x", count: columns)
        #expect(text == search.term && search.status == "2 of 2")
        search.findOlder()
        #expect(text == search.term && search.status == "1 of 2")
        search.findNewer()
        #expect(text == search.term && search.status == "2 of 2")
        search.findOlder()
        output(scroll)
        #expect(text == search.term && view.selection.active, "Also after it has moved")
    }

    @Test func shiftGoesOnFromAMatchAndNotFromADragBefore() throws {
        output("\r\n" + String(repeating: ",", count: columns - 4) + "word")
        try select(from: (6, columns - 1), over: (5, 90))
        session.search.present()
        session.search.term = "word"
        #expect(text == "word")
        try mouse(.leftMouseDown, 6, columns - 2, with: .shift)
        #expect(text == "rd")
        try mouse(.leftMouseUp, 6, columns - 2, with: .shift)
    }

    @Test func aWideCharacterIsTakenByEitherHalf() throws {
        output("\r\na界面b")
        #expect(try select(from: (6, 2), over: (6, 5)).last == "界面")
        #expect(try select(from: (6, 5), over: (6, 2)).last == "界面")
        #expect(try select(from: (6, 2), over: (6, 5), (6, 2)) == ["", "界面", ""], "But not by a mere click")
        // The second half has been erased, and the character still shows.
        output("\r\n" + String(repeating: ".", count: columns - 2) + "界b\u{1B}[8;\(columns)H\u{1B}[K")
        #expect(try select(from: (7, columns - 1), over: (8, 1)).last == "界b")
    }

    @Test func outputDuringTheDragMovesTheLineWhereItBegan() throws {
        try mouse(.leftMouseDown, 5, 1, clicks: 3)
        output(scroll)
        try mouse(.leftMouseDragged, 2, 1, clicks: 3)
        #expect(text == "\(long)\nlast")
        try mouse(.leftMouseDragged, 4, 1, clicks: 3)
        #expect(text == "last")
        try mouse(.leftMouseUp, 4, 1, clicks: 3)
    }

    @Test func outputDuringTheDragMovesTheLastColumnWhereItBegan() throws {
        try mouse(.leftMouseDown, 3, columns - 1)
        for (row, column) in [(3, columns - 1), (2, 90)] { try mouse(.leftMouseDragged, row, column) }
        output(scroll)
        try mouse(.leftMouseDragged, 2, 90)
        #expect(text == String(long.dropFirst(columns).prefix(columns).dropFirst(90).dropLast()))
        try mouse(.leftMouseUp, 2, 90)
    }

    @Test(arguments: [false, true]) func aDragOnTheSameLinesDoesNotTakeWhatWasWrittenThere(hearsLate: Bool) throws {
        self.hearsLate = hearsLate
        try mouse(.leftMouseDown, 3, 1, clicks: 3)
        // First its middle does not run on into its last row any more, then its first row not into the middle.
        for change in ["\u{1B}[4;9HX\u{1B}[K", "\u{1B}[3HNEW\u{1B}[K"] {
            output(change)
            try mouse(.leftMouseDragged, 3, 2, clicks: 3)
            #expect(text == long)
        }
        try mouse(.leftMouseUp, 3, 2, clicks: 3)
    }

    @Test func selectAllTakesTheLastColumn() throws {
        let rows = view.getTerminal().rows
        // Twice, so that there are lines above the screen.
        output("\u{1B}[?1049h\u{1B}[H" + String(repeating: full, count: rows * 2))
        for clicks in 1...3 {
            #expect(try select(clicks: clicks, from: (0, 5)).last??.count == [0, columns, columns * rows][clicks - 1])
            view.selectAll()
            #expect(text == String(repeating: full, count: rows), "After \(clicks) clicks")
            try mouse(.leftMouseDown, 1, 5, with: .shift)
            #expect(text == full + full.prefix(5), "And Shift goes on from the start")
            try mouse(.leftMouseUp, 1, 5, with: .shift)
        }
        // Also when the mouse has taken all of it already.
        try select(clicks: 3, from: (0, 5), over: (rows - 1, 5))
        view.selectAll()
        try mouse(.leftMouseDown, 1, 5, with: .shift)
        #expect(text == full + full.prefix(5))
        try mouse(.leftMouseUp, 1, 5, with: .shift)
        // Where the triple-click was does not matter any more, even when it scrolls away.
        try select(clicks: 3, from: (rows - 1, 5))
        view.selectAll()
        try mouse(.leftMouseDown, 0, 5, with: .shift)
        try mouse(.leftMouseUp, 0, 5, with: .shift)
        output("\u{1B}[T")
        #expect(view.selection.active && text == String(full.prefix(5)))
        // Dragging over everything is something else.
        output("\u{1B}[Hword \u{1B}[\(rows);\(columns - 4)Hword/")
        #expect(try select(clicks: 2, from: (0, 1), over: (rows - 1, columns - 3)).last??.hasSuffix("word") == true)
    }
}
