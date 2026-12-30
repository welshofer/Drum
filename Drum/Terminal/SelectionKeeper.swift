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
    private typealias Ends = (start: Position, end: Position)
    /// What SwiftTerm reported last, in which way of selecting, and what that became.
    private var gesture: (mode: SelectionService.SelectionMode, reported: Ends, completed: Ends)?
    /// What SwiftTerm reports meanwhile is only halfway there.
    private(set) var isCompleting = false
    private var isExact = false
    /// SwiftTerm is busy with a click or a drag. The button can be up again by now.
    private var isHandlingMouse = false
    /// What SwiftTerm reported last goes on from what was selected.
    private var goesOn = false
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
        return isUncertain || isOverwritten ? nil : terminal.text(from: range.first, to: range.last)
    }

    /// Whether there is something to copy, which a line break alone is not.
    /// Does not build all of a long text.
    var hasText: Bool {
        guard selection.active else { return false }
        if let text = selected?.text { return text.contains { !$0.isNewline } }
        if isUncertain || isOverwritten { return false }
        let (first, last) = range
        return (first.row...last.row).contains { row in
            terminal.bufferLine(atRow: row)?.text(in: terminal, from: row == first.row ? first.col : 0, to: row == last.row ? last.col : nil).isEmpty == false
        }
    }

    /// For Find, which knows the cells that it wants.
    func exactly(_ select: () -> Void) {
        (isExact, gesture) = (true, nil)
        select()
        isExact = false
    }

    func duringMouse(_ handle: () -> Void) {
        isHandlingMouse = true
        handle()
        isHandlingMouse = false
    }

    /// Makes a new selection what it looks like, because SwiftTerm highlights
    /// other cells than it copies. Copy, Find and VoiceOver all go by the result.
    func complete() {
        goesOn = false
        guard selection.active else { return gesture = nil }
        guard !isWriting, !isExact else { return }
        var reported: Ends = (selection.start, selection.end)
        let isAll = !isHandlingMouse && !isMouseDown() && reported.start == Position(col: 0, row: 0)
            && reported.end.col == terminal.cols - 1 && terminal.bufferLine(atRow: reported.end.row + 1) == nil
        // Everything else goes on from what is selected, also when the button is
        // up and Drum has not heard of it yet.
        if let gesture, gesture.mode == selection.selectionMode, !isAll {
            goesOn = true
            // Dragging moves only the end, except over words. The start is still ours.
            if gesture.mode != .word, reported.start == gesture.completed.start { reported.start = gesture.reported.start }
            // After a triple-click it goes by rows, and so does Shift, which can
            // take the other end for the start.
            if gesture.mode == .row {
                if isHandlingMouse, reported.start == gesture.completed.end { reported.start = gesture.reported.start }
                let isBackward = reported.end.row < reported.start.row
                (reported.start.col, reported.end.col) = isBackward ? (terminal.cols - 1, 0) : (0, terminal.cols - 1)
            }
            // While the mouse rests, SwiftTerm reports the same again and again. If
            // output has changed the lines since then, nobody has selected that.
            if reported == gesture.reported { return select(gesture.completed) }
        }
        if isAll {
            // Select All leaves behind how and where a double- or triple-click began.
            isCompleting = true
            selection.startSelection()
            selection.dragExtend(bufferPosition: reported.end)
            isCompleting = false
        }
        let completed = completed(reported)
        gesture = (selection.selectionMode, reported, completed)
        select(completed)
    }

    /// A word can be selected backwards only to look right. Shift-click has to go
    /// on from where it began.
    func undoReversal() {
        if selection.active, let gesture, gesture.mode == .word { select(gesture.reported) }
    }

    private func completed(_ reported: Ends) -> Ends {
        let edge = terminal.cols - 1
        var isBackward = Position.compare(reported.start, reported.end) == .after
        var (first, last) = isBackward ? (reported.end, reported.start) : reported
        guard first != last else { return reported }
        if selection.selectionMode == .row, first.col == 0, last.col == edge {
            // A triple-click takes a row. People expect the line as it was printed.
            while terminal.runsOn(intoRow: first.row) { first.row -= 1 }
            while terminal.runsOn(intoRow: last.row + 1) { last.row += 1 }
        }
        if last.col == edge {
            if selection.selectionMode == .word {
                // The word ends before the last column. Only when a selection goes
                // backward on one row does SwiftTerm not highlight that as well.
                isBackward = isBackward || first.row == last.row
            } else if !isBackward || first.row < last.row {
                last.col += 1 // The mouse gets no further, and it is highlighted.
            }
        }
        // Half of a wide character is highlighted as a whole.
        if first.col > 0, let line = terminal.bufferLine(atRow: first.row),
           line[first.col].getCharacter() == "\u{0}", line[first.col - 1].width == 2 { first.col -= 1 }
        return isBackward ? (last, first) : (first, last)
    }

    private func select(_ ends: Ends) {
        guard ends != (selection.start, selection.end) else { return }
        let mode = selection.selectionMode
        isCompleting = true
        selection.setSoftStart(bufferPosition: ends.start)
        // This way it takes any place, and keeps the row or word where dragging began.
        selection.selectionMode = .character
        selection.dragExtend(bufferPosition: ends.end)
        selection.selectionMode = mode
        isCompleting = false
    }

    /// Output moves the lines, and SwiftTerm moves the selection with them.
    private func moveGesture() {
        guard selection.active, let old = gesture else { return }
        let rows = selection.start.row - old.completed.start.row
        func moved(_ ends: Ends) -> Ends {
            (Position(col: ends.start.col, row: ends.start.row + rows), Position(col: ends.end.col, row: ends.end.row + rows))
        }
        if rows != 0 { gesture = (old.mode, moved(old.reported), moved(old.completed)) }
    }

    func duringOutput(_ write: () -> Void) {
        if selection.active, selected == nil { note() }
        isWriting = true
        write()
        moveGesture()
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
        if selection.active, isWriting || goesOn && isInItsPlace { return }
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

    /// Find knows what it has found, including blanks that nobody has printed.
    func note(_ found: String? = nil) {
        let (first, last) = range
        // A row is on the screen if there is none a whole screen further down.
        let rows = (first.row...last.row).suffix(terminal.rows).filter { terminal.bufferLine(atRow: $0 + terminal.rows) == nil }.count
        let isHalfDrawn = terminal.synchronizedOutputActive
        let text = found ?? (rows > last.row - first.row ? terminal.text(from: first, to: last) : nil)
        selected = Selected(ends: endLines, columns: [first.col, last.col], onScreen: lastLines(rows),
                            text: isHalfDrawn ? nil : text, isHalfDrawn: isHalfDrawn)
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

    /// What the last lines of the selection say. As in the text to copy, a line
    /// break counts only before more text. Blanks at the end of a row do not show,
    /// but they do count where the line runs on. Counted from the end, because
    /// output moves the selection up.
    private func lastLines(_ count: Int) -> [String] {
        let (first, last) = range
        var isFollowed = false
        return (0..<count).map { back in
            let row = last.row - back
            var text = terminal.bufferLine(atRow: row)?.text(in: terminal, from: row == first.row ? first.col : 0, to: row == last.row ? last.col : nil) ?? ""
            let runsOn = isFollowed && terminal.runsOn(intoRow: row + 1)
            isFollowed = isFollowed || !text.isEmpty
            while !runsOn, text.last == " " { text.removeLast() }
            return (isFollowed && row > first.row && !terminal.runsOn(intoRow: row) ? "\n" : "") + text
        }
    }
}
