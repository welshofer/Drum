import SwiftUI

/// The menus. What concerns a terminal goes to the one in front, or the last one
/// that was, as when the Settings window is.
struct DrumCommands: Commands {
    let state: AppState
    let windows: TerminalWindows

    private var terminal: TerminalSession? { state.current?.terminal }
    private var isOnlyOne: Bool { state.tubes.count < 2 }

    /// SwiftUI looks at what can be chosen when a menu opens, but not when someone
    /// uses a shortcut. Nothing would happen then.
    static func update() {
        for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] { menu.delegate?.menuNeedsUpdate?(menu) }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { windows.open() }
                .keyboardShortcut("n", modifiers: .command)
            Button("New Tab") { windows.openTab() }
                .keyboardShortcut("t", modifiers: .command)
        }
        // ⌘W closes a tab.
        CommandGroup(after: .saveItem) {
            Button("Close Window") { windows.closeWindow() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
        }
        CommandGroup(before: .windowArrangement) {
            Button("Show Previous Tab") { windows.showTab(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(isOnlyOne)
            Button("Show Next Tab") { windows.showTab(1) }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(isOnlyOne)
            Button("Move Tab to New Window") { windows.front?.moveTabToNewWindow(nil) }
                .disabled(isOnlyOne)
            Button("Merge All Windows") { windows.front?.mergeAllWindows(nil) }
                .disabled(isOnlyOne)
            Divider()
        }
        edit
        view
        CommandGroup(replacing: .help) {
            Link("Drum Help", destination: URL(string: "https://github.com/welshofer/Drum#using-drum")!)
                .keyboardShortcut("?", modifiers: .command)
        }
        CommandMenu("Tube") {
            Button("Power Cycle") { state.current.map(state.cyclePower) }
                .keyboardShortcut("r", modifiers: .command)
            Button("Reset Terminal") { terminal?.resetTerminal() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(terminal?.isRunning != true)
            Button("Retry Shell") { terminal?.retryLaunch() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(terminal?.canRetryLaunch != true)
        }
    }

    @CommandsBuilder private var edit: some Commands {
        CommandGroup(after: .pasteboard) {
            let search = terminal?.search
            Divider()
            Button("Find…") { search?.present() }
                .keyboardShortcut("f", modifiers: .command)
            Button("Find Next") { search?.findNewer() }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(search?.term.isEmpty != false)
            Button("Find Previous") { search?.findOlder() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(search?.term.isEmpty != false)
        }
        CommandGroup(after: .pasteboard) {
            Toggle("Use Option as Meta Key", isOn: Bindable(state).optionAsMeta)
                .keyboardShortcut("o", modifiers: [.option, .command])
            Button("Clear to Start") { terminal?.clearToStart() }
                .keyboardShortcut("k", modifiers: .command)
        }
    }

    @CommandsBuilder private var view: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Increase Font Size") { state.zoomFont(by: 1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(state.fontSize >= 48)
            Button("Decrease Font Size") { state.zoomFont(by: -1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(state.fontSize <= 8)
            Button("Reset Font Size") { state.resetFontZoom() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
            Button("Scroll to Top") { terminal?.view.scroll(toPosition: 0) }
                .keyboardShortcut(.home, modifiers: .command)
            Button("Scroll to Bottom") { terminal?.view.scroll(toPosition: 1) }
                .keyboardShortcut(.end, modifiers: .command)
            Button("Page Up") { terminal?.view.pageUp() }
                .keyboardShortcut(.pageUp, modifiers: .command)
            Button("Page Down") { terminal?.view.pageDown() }
                .keyboardShortcut(.pageDown, modifiers: .command)
        }
    }
}
