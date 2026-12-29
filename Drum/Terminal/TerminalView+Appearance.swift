import AppKit
import SwiftTerm

extension SwiftTerm.TerminalView {
    /// The pinned font setter calls resize → DECSTR when the frame is nonzero.
    /// Its zero-size guard lets us rebuild font metrics first, then use the
    /// ordinary frame-size path, which resizes the terminal without a soft reset.
    /// Keep this synchronous on the main actor: no zero-sized frame is presented.
    @MainActor
    func setAppearanceFont(_ newFont: NSFont) {
        let size = frame.size
        setFrameSize(.zero)
        font = newFont
        setFrameSize(size)
        needsDisplay = true
    }
}

extension DrumTerminalView {
    var cursorBlinks: Bool {
        switch cursorStyle {
        case .blinkBlock, .blinkUnderline, .blinkBar: !prefersStillCursor
        default: false
        }
    }

    /// The cursor's row in the view, or nil once scrolling up has moved it out of
    /// sight. SwiftTerm leaves the cursor's frame where it was then.
    var cursorRow: Int? {
        let terminal = getTerminal()
        let end = terminal.buffer.yDisp + terminal.rows
        // Each line below the view pushes the cursor down by one row.
        var row = terminal.buffer.y
        while row < terminal.rows, terminal.bufferLine(atRow: end + row - terminal.buffer.y) != nil { row += 1 }
        return row < terminal.rows ? row : nil
    }

    /// Height of one text row in points, derived from public API only.
    var rowHeight: CGFloat {
        let rows = getTerminal().rows
        guard rows > 0 else { return 0 }
        return getOptimalFrameSize().height / CGFloat(rows)
    }
}
