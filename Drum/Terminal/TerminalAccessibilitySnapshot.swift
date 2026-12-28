import Foundation
import SwiftTerm

/// Remembers each line's text until SwiftTerm says that line changed. Assistive
/// apps ask many questions in a row, and almost every line stays the same.
final class TerminalLineTexts {
    private struct Entry { let line: BufferLine; let generation: UInt64; let text: String; let length: Int }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private(set) var conversions = 0

    func text(of line: BufferLine, in terminal: Terminal) -> (text: String, length: Int) {
        let id = ObjectIdentifier(line)
        if let entry = entries[id], entry.generation == line.generation { return (entry.text, entry.length) }
        conversions += 1
        let text = line.accessibilityText(in: terminal)
        entries[id] = Entry(line: line, generation: line.generation, text: text, length: text.utf16.count)
        return (text, text.utf16.count)
    }

    /// An entry keeps its line alive, so that no other line can take over its
    /// identity. Let go of lines that have left the buffer.
    func forget(allExcept lines: [BufferLine]) {
        guard entries.count > lines.count * 2 else { return }
        let ids = Set(lines.map(ObjectIdentifier.init))
        entries = entries.filter { ids.contains($0.key) }
    }
}

private extension BufferLine {
    /// The whole line without trailing blanks, or all of it before `column`.
    func accessibilityText(in terminal: Terminal, before column: Int? = nil) -> String {
        translateToString(trimRight: column == nil, endCol: column.map { min(max($0, 0), terminal.cols) } ?? -1,
                          skipNullCellsFollowingWide: true, characterProvider: { terminal.getCharacter(for: $0) })
            .replacingOccurrences(of: "\u{0}", with: " ")
    }
}

/// UTF-16 text coordinates derived from SwiftTerm's public buffer API.
/// Wide-cell padding is omitted; combined characters use SwiftTerm's decoder.
struct TerminalAccessibilitySnapshot {
    let text: NSString
    let lines: [NSRange]
    let selectedRange: NSRange
    let visibleRange: NSRange
    let caretLine: Int

    init(terminal: Terminal, selection: SelectionService, texts: TerminalLineTexts) {
        var value = ""
        var length = 0
        var ranges: [NSRange] = []
        var bufferLines: [BufferLine] = []
        var row = 0
        while let line = terminal.bufferLine(atRow: row) {
            bufferLines.append(line)
            row += 1
        }
        texts.forget(allExcept: bufferLines)
        let activeCaretLine = min(max(0, bufferLines.count - terminal.rows + terminal.buffer.y),
                                  max(0, bufferLines.count - 1))
        for (row, line) in bufferLines.enumerated() {
            if row > 0, !line.isWrapped { value.append("\n"); length += 1 }
            var (lineText, lineLength) = texts.text(of: line, in: terminal)
            if row == activeCaretLine {
                // Cursor movement can leave the insertion point beyond text.
                // Include its blank-cell prefix before calculating ANY row offset.
                let prefix = line.accessibilityText(in: terminal, before: terminal.buffer.x)
                if prefix.utf16.count > lineLength { (lineText, lineLength) = (prefix, prefix.utf16.count) }
            }
            ranges.append(NSRange(location: length, length: lineLength))
            value += lineText
            length += lineLength
        }
        text = value as NSString
        lines = ranges
        func offset(_ position: Position) -> Int {
            guard !ranges.isEmpty else { return 0 }
            let row = min(max(position.row, 0), ranges.count - 1)
            guard let line = terminal.bufferLine(atRow: row) else { return ranges[row].location }
            let prefix = line.accessibilityText(in: terminal, before: position.col)
            return ranges[row].location + min(prefix.utf16.count, ranges[row].length)
        }
        caretLine = activeCaretLine
        if selection.active {
            let first = offset(selection.start)
            let last = offset(selection.end)
            selectedRange = NSRange(location: min(first, last), length: abs(last - first))
        } else {
            selectedRange = NSRange(location: offset(Position(col: terminal.buffer.x, row: caretLine)), length: 0)
        }
        if ranges.isEmpty {
            visibleRange = NSRange(location: 0, length: 0)
        } else {
            let first = min(max(terminal.buffer.yDisp, 0), ranges.count - 1)
            let last = min(first + terminal.rows - 1, ranges.count - 1)
            visibleRange = NSRange(location: ranges[first].location,
                                   length: NSMaxRange(ranges[last]) - ranges[first].location)
        }
    }

    func string(for range: NSRange) -> String? {
        guard range.location >= 0, range.length >= 0, range.location <= text.length,
              range.length <= text.length - range.location else { return nil }
        return text.substring(with: range)
    }
}
