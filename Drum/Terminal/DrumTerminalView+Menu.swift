import AppKit

extension DrumTerminalView {
    /// SwiftTerm has no menu of its own and never passes a right click on. A
    /// control-click does reach programs that read the mouse, so leave it to them.
    override func menu(for event: NSEvent) -> NSMenu? {
        if event.type == .leftMouseDown, getTerminal().mouseMode != .off { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        for item in menu.items { item.target = self }
        return menu
    }
}
