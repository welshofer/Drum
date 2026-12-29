import SwiftTerm

/// What people see of the lines. SwiftTerm keeps more than that.
extension Terminal {
    /// Whether the line in the row above goes on in this one. SwiftTerm marks the
    /// row when text runs on into it, and leaves the mark when a program puts
    /// something else there. Text that runs on has filled the row above, unless a
    /// wide character was next and had no room.
    func runsOn(intoRow row: Int) -> Bool {
        guard let line = bufferLine(atRow: row), line.isWrapped, let above = bufferLine(atRow: row - 1) else { return false }
        let length = above.length(in: self)
        return length == cols || length == cols - 1 && line[0].width == 2
    }

    /// Blank lines count only between others, and so does the end of a line.
    func text(from first: Position, to last: Position) -> String {
        var (text, breaks) = ("", "")
        for row in first.row...max(first.row, last.row) {
            guard let line = bufferLine(atRow: row) else { break }
            if row > first.row, !runsOn(intoRow: row) { breaks += "\n" }
            let part = line.text(in: self, from: row == first.row ? first.col : 0, to: row == last.row ? last.col : cols)
            guard !part.isEmpty else { continue }
            text += breaks + part
            breaks = ""
        }
        return text
    }
}

extension BufferLine {
    /// Up to the last character before this column, or before the edge: a
    /// full-screen program's lines keep what a narrower window has cut off.
    func length(in terminal: Terminal, before column: Int? = nil) -> Int {
        let (limit, length) = (min(column ?? terminal.cols, terminal.cols), getTrimmedLength())
        guard length > limit else { return length }
        guard let last = (0..<limit).last(where: { self[$0].getCharacter() != "\u{0}" }) else { return 0 }
        return min(last + Int(self[last].width), limit)
    }

    /// Without the blanks after the last character.
    func text(in terminal: Terminal, from start: Int = 0, to end: Int? = nil) -> String {
        cells(in: terminal, from: start, to: length(in: terminal, before: end))
    }

    func cells(in terminal: Terminal, from start: Int = 0, to end: Int) -> String {
        let end = min(end, terminal.cols, count)
        guard start < end else { return "" }
        return translateToString(startCol: start, endCol: end, skipNullCellsFollowingWide: true, characterProvider: { terminal.getCharacter(for: $0) })
            .replacingOccurrences(of: "\u{0}", with: " ")
    }
}
