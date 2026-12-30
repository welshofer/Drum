import AppKit
import Observation
import SwiftTerm

/// Finds text on the screen and in the scrollback, and selects it. SwiftTerm has
/// a find bar of its own, but in the view that CRT mode hides, so Drum shows one
/// above the picture.
@MainActor @Observable
final class TerminalSearch {
    private(set) var isPresented = false
    /// Changes when Find is chosen again, so the field can take typing back.
    private(set) var focusRequests = 0
    private(set) var status = ""
    /// The bar makes way for a match in the lines that it would cover.
    private(set) var isAtBottom = false
    var term = "" {
        didSet { if term != oldValue { find(.fromHere) } }
    }
    @ObservationIgnored private weak var view: DrumTerminalView?
    /// The find bar is in the same one.
    var window: NSWindow? { view?.window }
    @ObservationIgnored private var counting: Task<Void, Never>?
    /// The selection that is a match. The user can have another one since.
    @ObservationIgnored private var match: Int?
    private enum Direction { case fromHere, older, newer }

    init(view: DrumTerminalView) {
        self.view = view
    }

    /// Looks for the selected text, if that is on one line.
    func present() {
        let wasPresented = isPresented
        isPresented = true
        focusRequests += 1
        view?.window?.makeKeyAndOrderFront(nil)
        let selected = view?.keeper.text ?? ""
        if selected.contains(where: \.isNewline) {
            count()
        } else if !selected.isEmpty, selected != term {
            term = selected
        } else if !wasPresented {
            find(.fromHere)
        }
    }

    /// The match stays selected, ready to copy, and typing returns to the shell.
    func dismiss() {
        isPresented = false
        view?.window?.makeFirstResponder(view)
    }

    func findOlder() { find(.older) }
    func findNewer() { find(.newer) }

    /// Goes on from the selection, or from the end: what someone looks for in a
    /// terminal is usually the latest output.
    private func find(_ direction: Direction) {
        guard let view else { return }
        let text = view.searchText
        let matches = text.matches(of: term)
        let here = view.selection.active ? view.keeper.range : nil
        let (start, end) = (here.map { text.offset(of: $0.first) } ?? text.end, here.map { text.offset(of: $0.last) } ?? text.end)
        let found = switch direction {
        case .fromHere: matches.last { $0.location <= start } ?? matches.last
        case .older: matches.last { NSMaxRange($0) <= start } ?? matches.last
        case .newer: matches.first { $0.location >= end } ?? matches.first
        }
        if let found, let cells = text.cells(of: found) {
            select(cells, saying: text[found], in: view)
        } else if isMatchSelected {
            view.selection.selectNone()
        }
        show(matches, current: found)
    }

    private func select(_ cells: (start: Position, end: Position), saying text: String, in view: DrumTerminalView) {
        // Backwards, because SwiftTerm draws one cell too many when a selection
        // ends just before the last column. `setSelection` would leave that out.
        view.keeper.exactly {
            view.selection.startSelection(row: cells.end.row - view.getTerminal().buffer.yDisp, col: cells.end.col)
            view.selection.dragExtend(bufferPosition: cells.start)
        }
        view.keeper.note(text)
        match = view.keeper.selections
        let (top, rows) = (view.getTerminal().buffer.yDisp, view.getTerminal().rows)
        let lines = cells.end.row - cells.start.row + 1
        if cells.start.row < top || cells.end.row >= top + rows {
            view.scrollTo(row: cells.start.row - max(0, (rows - lines) / 2))
        }
    }

    private var isMatchSelected: Bool { view?.selection.active == true && view?.keeper.selections == match }

    private func show(_ matches: [NSRange], current: NSRange?) {
        status = if term.isEmpty { "" } else if matches.isEmpty { "No matches" } else if let index = matches.firstIndex(where: { $0 == current }) {
            "\(index + 1) of \(matches.count)"
        } else { matches.count == 1 ? "1 match" : "\(matches.count) matches" }
        makeWay()
    }

    /// The bar covers up to 34 points of the terminal at either end.
    private func makeWay() {
        guard isMatchSelected, let view else { return isAtBottom = false }
        let (range, top) = (view.keeper.range, view.getTerminal().buffer.yDisp)
        let start = CGFloat(range.first.row - top) * view.rowHeight
        let end = CGFloat(range.last.row - top + 1) * view.rowHeight
        isAtBottom = start < 34 && end > 0 && end <= view.bounds.height - 34
    }

    private func count() {
        guard let view else { return }
        let text = view.searchText
        let current = view.selection.active ? view.keeper.range : nil
        show(text.matches(of: term), current: current.map {
            NSRange(location: text.offset(of: $0.first), length: text.offset(of: $0.last) - text.offset(of: $0.first))
        })
    }

    /// The text or the selection changed. A busy program does that all the time.
    func countAgainSoon() {
        guard isPresented, counting == nil else { return }
        counting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.counting = nil
            if self?.isPresented == true { self?.count() }
        }
    }
}
