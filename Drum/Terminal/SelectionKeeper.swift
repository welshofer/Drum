import AppKit
import SwiftTerm

/// Keeps a selection on the text it was made on while a program prints.
/// SwiftTerm moves it along with scrolling lines, but does not end it when those
/// lines go away or when a program writes other text over them.
@MainActor final class SelectionKeeper {
    /// What was selected when the last output arrived.
    private struct Selected {
        /// Where it starts and ends. Output moves these lines to other rows.
        let ends: [BufferLine?]
        let columns: [Int]
        /// What its lines on the screen said. Those above it cannot change.
        let onScreen: [String]
        /// All of it, if all of it was on the screen.
        let text: String?
        /// A program was in the middle of a picture, so this may never have shown.
        let isHalfDrawn: Bool
    }

    private unowned let terminal: Terminal
    private unowned let selection: SelectionService
    private var selected: Selected?
    private(set) var isWriting = false
    private var watching: Task<Void, Never>?
    private var misses = 0
    /// Counts the selections, so that one can be told from the next.
    private(set) var selections = 0
    /// Tests replace this.
    var isMouseDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }

    init(terminal: Terminal, selection: SelectionService) {
        self.terminal = terminal
        self.selection = selection
    }

    /// What was selected, never what a program has written over it since. If
    /// that is no longer known, there is nothing to copy.
    var text: String? {
        guard selection.active else { return nil }
        if let text = selected?.text { return text }
        return isUncertain || isOverwritten ? nil : selection.getSelectedText()
    }

    /// Whether there is something to copy, which a line break alone is not.
    /// Does not build all of a long text.
    var hasText: Bool {
        guard selection.active else { return false }
        if let text = selected?.text { return text.contains { !$0.isNewline } }
        if isUncertain || isOverwritten { return false }
        let (first, last) = range
        return (first.row...last.row).contains { row in
            !terminal.getText(start: row == first.row ? first : Position(col: 0, row: row),
                              end: row == last.row ? last : Position(col: terminal.cols, row: row)).isEmpty
        }
    }

    func duringOutput(_ write: () -> Void) {
        if selection.active, selected == nil { note() }
        isWriting = true
        write()
        endIfItsLinesAreGone()
        isWriting = false
        watch()
    }

    /// Look after every scroll as well: later output could put other text
    /// between the same two lines.
    func endIfItsLinesAreGone() {
        if isWriting, selection.active, !isInItsPlace { selection.selectNone() }
    }

    /// Output only moves the selection, and while a drag rests at the edge of
    /// the screen, SwiftTerm keeps reporting the same one. Everything else makes
    /// it a new one.
    func selectionChanged() {
        if selection.active, isWriting || isMouseDown() && isInItsPlace { return }
        selected = nil
        misses = 0
        selections += 1
    }

    /// Ends the selection when it held other text twice in a row. Many programs
    /// erase a line first and then write the same again. Returns whether to look
    /// once more.
    func look() -> Bool {
        guard isOverwritten else {
            misses = 0
            return false
        }
        // The program holds back the picture, so the old text is still on show.
        if terminal.synchronizedOutputActive { return true }
        misses += 1
        if misses == 2 { selection.selectNone() }
        return misses == 1
    }

    private func watch() {
        guard watching == nil, selection.active, selected?.onScreen.isEmpty == false else { return }
        watching = Task { [weak self] in
            repeat { try? await Task.sleep(for: .milliseconds(100)) } while self?.look() == true
            self?.watching = nil
        }
    }

    private func note() {
        let (first, last) = range
        // A row is on the screen if there is none a whole screen further down.
        let rows = (first.row...last.row).suffix(terminal.rows).filter { terminal.bufferLine(atRow: $0 + terminal.rows) == nil }.count
        let isHalfDrawn = terminal.synchronizedOutputActive
        selected = Selected(ends: endLines, columns: [first.col, last.col], onScreen: lastLines(rows),
                            text: !isHalfDrawn && rows > last.row - first.row ? selection.getSelectedText() : nil, isHalfDrawn: isHalfDrawn)
    }

    /// Whether the lines can hold something now that never shows, with nothing
    /// known from before.
    private var isUncertain: Bool { terminal.synchronizedOutputActive && selected?.isHalfDrawn != false }

    private var isInItsPlace: Bool {
        guard let selected else { return false }
        return [range.first.col, range.last.col] == selected.columns && endLines.elementsEqual(selected.ends, by: ===)
    }

    private var isOverwritten: Bool {
        guard let selected else { return false }
        return lastLines(selected.onScreen.count) != selected.onScreen
    }

    var range: (first: Position, last: Position) {
        let (start, end) = (selection.start, selection.end)
        return Position.compare(start, end) == .after ? (end, start) : (start, end)
    }

    private var endLines: [BufferLine?] {
        [range.first, range.last].map { terminal.bufferLine(atRow: $0.row) }
    }

    /// What the last lines of the selection say. Text further right would add
    /// blanks to them, so leave those out, except where a line runs on into the
    /// next. Counted from the end, because output moves the selection up.
    private func lastLines(_ count: Int) -> [String] {
        let (first, last) = range
        // A selection can reach the start of a line and take nothing from it.
        let lastRow = last.col > 0 ? last.row : max(first.row, last.row - 1)
        return (0..<count).map { back in
            let row = last.row - back
            guard row <= lastRow, let line = terminal.bufferLine(atRow: row) else { return "" }
            var text = line.translateToString(trimRight: true, startCol: row == first.row ? first.col : 0, endCol: row == last.row ? last.col : -1,
                                              skipNullCellsFollowingWide: true, characterProvider: { self.terminal.getCharacter(for: $0) })
            let runsOn = row < lastRow && terminal.bufferLine(atRow: row + 1)?.isWrapped == true
            while !runsOn, let end = text.last, end == " " || end == "\u{0}" { text.removeLast() }
            return (row > first.row && !line.isWrapped ? "\n" : "") + text.replacingOccurrences(of: "\u{0}", with: " ")
        }
    }
}
