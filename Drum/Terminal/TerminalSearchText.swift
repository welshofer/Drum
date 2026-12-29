import Foundation
import SwiftTerm

/// The text of all lines as Find sees it, joined where a line runs on into the
/// next, and the way back from there to the cells.
struct TerminalSearchText {
    private let terminal: Terminal
    private let text: NSString
    /// The part of the text that each row has.
    private let rows: [NSRange]

    init(terminal: Terminal, texts: TerminalLineTexts) {
        var (text, length) = ("", 0)
        var rows: [NSRange] = []
        var lines: [BufferLine] = []
        // A full-screen program's lines keep what a narrower window cut off.
        var isCut = false
        while let line = terminal.bufferLine(atRow: rows.count) {
            if !rows.isEmpty, !line.isWrapped || isCut { text.append("\n"); length += 1 }
            isCut = line.count > terminal.cols && line.getTrimmedLength() > terminal.cols
            let part = isCut ? line.accessibilityText(in: terminal, before: terminal.cols) : texts.text(of: line, in: terminal).text
            text += part
            rows.append(NSRange(location: length, length: part.utf16.count))
            length += part.utf16.count
            lines.append(line)
        }
        texts.forget(allExcept: lines)
        (self.terminal, self.text, self.rows) = (terminal, text as NSString, rows)
    }

    var end: Int { text.length }

    /// Every place that has this term, in any case. They do not overlap.
    func matches(of term: String) -> [NSRange] {
        var found: [NSRange] = []
        var next = 0
        while !term.isEmpty, next < text.length {
            let match = text.range(of: term, options: .caseInsensitive, range: NSRange(location: next, length: text.length - next))
            guard match.location != NSNotFound, match.length > 0 else { break }
            // One cell can hold several joined emoji. Part of a cell is no match.
            if text.rangeOfComposedCharacterSequences(for: match) == match {
                found.append(match)
                next = NSMaxRange(match)
            } else { next = NSMaxRange(text.rangeOfComposedCharacterSequence(at: match.location)) }
        }
        return found
    }

    func offset(of position: Position) -> Int {
        guard rows.indices.contains(position.row), let line = terminal.bufferLine(atRow: position.row) else { return position.row < 0 ? 0 : end }
        return rows[position.row].location + min(line.accessibilityText(in: terminal, before: position.col).utf16.count, rows[position.row].length)
    }

    /// Where a match starts, and the place after its last cell.
    func cells(of match: NSRange) -> (start: Position, end: Position)? {
        guard let first = rows.lastIndex(where: { $0.location <= match.location }),
              let last = rows.lastIndex(where: { $0.location < NSMaxRange(match) }) else { return nil }
        return (Position(col: column(after: match.location - rows[first].location, in: first), row: first),
                Position(col: column(after: NSMaxRange(match) - rows[last].location, in: last), row: last))
    }

    /// The last column that has at most this much of its row's text before it.
    private func column(after length: Int, in row: Int) -> Int {
        guard let line = terminal.bufferLine(atRow: row) else { return 0 }
        var (low, high) = (0, terminal.cols)
        while low < high {
            let middle = (low + high + 1) / 2
            if line.accessibilityText(in: terminal, before: middle).utf16.count <= length { low = middle } else { high = middle - 1 }
        }
        return low
    }
}
