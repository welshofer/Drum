import Accessibility
import AppKit
import SwiftTerm

/// One native text surface for input and output, independent of CRT opacity.
/// The picture remains decorative; this view exposes scrollback and selection.
class AccessibleTerminalView: LocalProcessTerminalView {
    private let lineTexts = TerminalLineTexts()
    private var selectionIsAlternate = false
    private(set) lazy var keeper = SelectionKeeper(terminal: getTerminal(), selection: selection)
    weak var search: TerminalSearch?
    var searchText: TerminalSearchText { TerminalSearchText(terminal: getTerminal(), texts: lineTexts) }
    private var snapshot: TerminalAccessibilitySnapshot {
        TerminalAccessibilitySnapshot(terminal: getTerminal(), selection: selection, texts: lineTexts)
    }

    /// System Settings → Accessibility → Prefer non-blinking cursor.
    var prefersStillCursor = false {
        didSet {
            guard prefersStillCursor != oldValue else { return }
            cursorStyleChanged(source: getTerminal(), newStyle: getTerminal().options.cursorStyle)
            // SwiftTerm makes the cursor one cell wide there, and as wide as the
            // character under it only after output, which would clear the
            // selection of a program that reads the mouse.
            let reportsMouse = allowMouseReporting
            allowMouseReporting = false
            feed(byteArray: [])
            allowMouseReporting = reportsMouse
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let name = AccessibilitySettings.prefersNonBlinkingTextInsertionIndicatorDidChangeNotification
        NotificationCenter.default.removeObserver(self, name: name, object: nil)
        guard window != nil else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(followCursorSetting), name: name, object: nil)
        followCursorSetting()
    }

    @objc private func followCursorSetting() {
        prefersStillCursor = AccessibilitySettings.prefersNonBlinkingTextInsertionIndicator
    }

    /// SwiftTerm's own cursor, which shows while the CRT effect is off.
    override func cursorStyleChanged(source: Terminal, newStyle: CursorStyle) {
        let still: CursorStyle = switch newStyle {
        case .blinkBlock, .steadyBlock: .steadyBlock
        case .blinkUnderline, .steadyUnderline: .steadyUnderline
        case .blinkBar, .steadyBar: .steadyBar
        }
        super.cursorStyleChanged(source: source, newStyle: prefersStillCursor ? still : newStyle)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func isAccessibilityHidden() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { "Terminal" }
    override func accessibilityValue() -> Any? { snapshot.text as String }
    override func accessibilityNumberOfCharacters() -> Int { snapshot.text.length }
    override func accessibilitySelectedTextRange() -> NSRange { snapshot.selectedRange }
    override func accessibilitySelectedTextRanges() -> [NSValue]? {
        [NSValue(range: snapshot.selectedRange)]
    }
    override func accessibilitySelectedText() -> String? {
        let value = snapshot
        return value.string(for: value.selectedRange)
    }
    override func accessibilityVisibleCharacterRange() -> NSRange { snapshot.visibleRange }
    override func accessibilityInsertionPointLineNumber() -> Int { snapshot.caretLine }
    override func accessibilityString(for range: NSRange) -> String? { snapshot.string(for: range) }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        snapshot.string(for: range).map { NSAttributedString(string: $0) }
    }
    override func accessibilityRange(forLine line: Int) -> NSRange {
        let value = snapshot
        return value.lines.indices.contains(line) ? value.lines[line] : NSRange(location: NSNotFound, length: 0)
    }
    override func accessibilityLine(for index: Int) -> Int {
        let value = snapshot
        guard index >= 0, index <= value.text.length else { return NSNotFound }
        return value.lines.lastIndex { $0.location <= index } ?? 0
    }
    override func accessibilityRange(for index: Int) -> NSRange {
        let value = snapshot
        guard index >= 0, index < value.text.length else {
            return NSRange(location: index == value.text.length ? index : NSNotFound, length: 0)
        }
        return value.text.rangeOfComposedCharacterSequence(at: index)
    }
    override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }
    override func setAccessibilityFocused(_ focused: Bool) {
        if focused { window?.makeFirstResponder(self) }
    }
    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(setAccessibilityValue(_:)) ||
            selector == #selector(setAccessibilitySelectedText(_:)) ||
            selector == #selector(setAccessibilitySelectedTextRange(_:)) ||
            selector == #selector(setAccessibilitySelectedTextRanges(_:)) {
            return false
        }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    /// SwiftTerm clears the selection at every output while it may report the
    /// mouse. It has none to report in here, so text can be selected and copied
    /// under a program that keeps printing, whether it reads the mouse or not.
    override func dataReceived(slice: ArraySlice<UInt8>) {
        allowMouseReporting = false
        keeper.duringOutput { super.dataReceived(slice: slice) }
        allowMouseReporting = getTerminal().mouseMode != .off
    }

    /// A click ends the selection, also if it is for the program. With Shift it
    /// is for Drum and extends it, unless the program claims that as well.
    override func mouseDown(with event: NSEvent) {
        let (terminal, isShifted) = (getTerminal(), event.modifierFlags.contains(.shift))
        if terminal.mouseMode != .off, terminal.mouseShiftCapture || !isShifted { selection.selectNone() }
        if isShifted { keeper.undoReversal() }
        super.mouseDown(with: event)
    }

    /// A message of Drum's own. It is output as well, as far as a selection goes.
    func show(_ message: String) {
        dataReceived(slice: Array(message.utf8)[...])
    }

    override func scrolled(source terminal: Terminal, yDisp: Int) {
        super.scrolled(source: terminal, yDisp: yDisp)
        keeper.endIfItsLinesAreGone()
    }

    /// The other screen shows other text in the same place. SwiftTerm also calls
    /// this when a program asks for the screen it already has.
    override func bufferActivated(source: Terminal) {
        super.bufferActivated(source: source)
        // At first, that one has room for 25 lines, and a lower window would keep some that have scrolled away.
        if source.isCurrentBufferAlternate { source.buffer.changeHistorySize(nil) }
        if selection?.active == true, source.isCurrentBufferAlternate != selectionIsAlternate { selection.selectNone() }
        applyScrollback(to: source)
    }

    /// Lines to keep above the screen.
    var scrollback = 500 { didSet { applyScrollback(to: getTerminal()) } }

    /// Dropping the oldest lines moves the others up. A selection would end up
    /// on other text. SwiftTerm also moves the cursor that a program saved,
    /// though that is a place on the screen. A full-screen program saves one for
    /// the normal screen, out of reach here, so wait until it is back.
    private func applyScrollback(to terminal: Terminal) {
        let current = terminal.options.scrollback
        guard scrollback != current, !terminal.isCurrentBufferAlternate else { return }
        let savedRow = terminal.buffer.savedY
        if scrollback < current { selection.selectNone() }
        changeScrollback(scrollback)
        terminal.buffer.savedY = savedRow
    }

    /// Another window size or font size can cut off more or less of each line.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        search?.countAgainSoon()
    }

    override func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {
        super.rangeChanged(source: source, startY: startY, endY: endY)
        search?.countAgainSoon()
        NSAccessibility.post(element: self, notification: .valueChanged)
        NSAccessibility.post(element: self, notification: .selectedTextChanged)
    }
    override func copy(_ sender: Any) {
        guard keeper.hasText, let text = keeper.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// SwiftTerm offers Copy for any selection, also one without text, as after
    /// a double-click on a comma or beside a line. That would empty the clipboard.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)), !keeper.hasText { return false }
        return super.validateUserInterfaceItem(item)
    }

    override func selectionChanged(source: Terminal) {
        guard !keeper.isCompleting else { return }
        keeper.complete()
        super.selectionChanged(source: source)
        keeper.selectionChanged()
        if selection.active {
            selectionIsAlternate = source.isCurrentBufferAlternate
            // Select All reaches past the last line, where new ones would join it.
            if source.bufferLine(atRow: 0) != nil, source.bufferLine(atRow: selection.end.row) == nil {
                return selection.setSelection(start: selection.start, end: selection.end)
            }
        }
        search?.countAgainSoon()
        NSAccessibility.post(element: self, notification: .selectedTextChanged)
    }
}
