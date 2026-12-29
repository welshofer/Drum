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

    /// Services of other apps can use the selected text, from the app menu and
    /// the right-click menu. None of them gets to type here.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        let returnsNothing = returnType?.rawValue.isEmpty ?? true // AppKit may say it either way.
        guard sendType == .string, returnsNothing else { return super.validRequestor(forSendType: sendType, returnType: returnType) }
        return keeper.hasText ? self : nil
    }
}

extension DrumTerminalView: @MainActor NSServicesMenuRequestor {
    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard types.contains(.string), keeper.hasText, let text = keeper.text else { return false }
        pboard.clearContents()
        return pboard.setString(text, forType: .string)
    }
}
