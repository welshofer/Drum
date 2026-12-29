import AppKit
import SwiftUI

@main
struct DrumApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // One ordinary window: title bar, resizable, zoomable, full screen if
        // you like. Maximise it on whichever display you are using.
        Window("Drum", id: "terminal") {
            RootView()
                .environment(delegate.state)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1280, height: 400)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .pasteboard) {
                let search = delegate.state.terminal.search
                Divider()
                Button("Find…") { search.present() }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Find Next") { search.findNewer() }
                    .keyboardShortcut("g", modifiers: .command)
                    .disabled(search.term.isEmpty)
                Button("Find Previous") { search.findOlder() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(search.term.isEmpty)
            }
            CommandGroup(after: .pasteboard) {
                Toggle("Use Option as Meta Key", isOn: Bindable(delegate.state).optionAsMeta)
                    .keyboardShortcut("o", modifiers: [.option, .command])
                Button("Clear to Start") { delegate.state.terminal.clearToStart() }
                    .keyboardShortcut("k", modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                let view = delegate.state.terminal.view
                Button("Increase Font Size") { delegate.state.zoomFont(by: 1) }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(delegate.state.fontSize >= 48)
                Button("Decrease Font Size") { delegate.state.zoomFont(by: -1) }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(delegate.state.fontSize <= 8)
                Button("Reset Font Size") { delegate.state.resetFontZoom() }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
                Button("Scroll to Top") { view.scroll(toPosition: 0) }
                    .keyboardShortcut(.home, modifiers: .command)
                Button("Scroll to Bottom") { view.scroll(toPosition: 1) }
                    .keyboardShortcut(.end, modifiers: .command)
                Button("Page Up") { view.pageUp() }
                    .keyboardShortcut(.pageUp, modifiers: .command)
                Button("Page Down") { view.pageDown() }
                    .keyboardShortcut(.pageDown, modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                Link("Drum Help", destination: URL(string: "https://github.com/welshofer/Drum#using-drum")!)
                    .keyboardShortcut("?", modifiers: .command)
            }
            CommandMenu("Tube") {
                Button("Power Cycle") { delegate.state.cyclePower() }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Reset Terminal") { delegate.state.terminal.resetTerminal() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(!delegate.state.terminal.isRunning)
                Button("Retry Shell") { delegate.state.terminal.retryLaunch() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(!delegate.state.terminal.canRetryLaunch)
            }
        }

        Settings {
            SettingsView()
                .environment(delegate.state)
        }
        .defaultSize(width: 500, height: 748)
    }
}

/// Owns `AppState`; handles launch prep and the power-off on quit.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    private let dockBell = DockBell()
    private var quitArmed = false
    static let question = (title: "A program is still running", message: "It ends when Drum quits, and what it has not saved is lost.")
    /// Tests replace these.
    var isHidden: () -> Bool = { NSApp.isHidden }
    var quitAgain: () -> Void = { NSApp.terminate(nil) }
    var mayEndTheProgram: () -> Bool = {
        NSApp.unhide(nil)
        NSApp.activate()
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = question
        alert.addButton(withTitle: "Quit").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// macOS would offer accented letters for a held key and repeat no letter at
    /// all. It looks once, so say so before the first key. If someone has set
    /// this for all apps, that still counts.
    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        state.audio.bellMissed = dockBell.show
        state.audio.setActive(NSApp.isActive)
        NSApp.registerServicesMenuSendTypes([.string], returnTypes: [])
        DrumBundle.prepareForLaunch()
        DrumBundle.armSnapshots(state: state)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        state.audio.setActive(true)
    }

    func applicationWillResignActive(_ notification: Notification) {
        state.audio.setActive(false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        state.terminal.shutdown()
        state.audio.setPoweredOn(false)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// ⌘Q plays the 300 ms power-off before the process goes away: the first
    /// request is cancelled, the transition runs, then terminate is asked
    /// again with `quitArmed` set. (`.terminateLater` is not used: AppKit then
    /// waits in a run-loop mode that never services the main-actor task.)
    ///
    /// A quit that comes from loginwindow (log out, restart, shut down) is
    /// answered at once: refusing it even briefly aborts the whole logout.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Otherwise SwiftUI has asked already, with the window.
        if isHidden(), state.terminal.foreground.isBusy, !mayEndTheProgram() { return .terminateCancel }
        state.terminal.shutdown()
        if quitArmed || !state.isPoweredOn || Self.isSystemQuit { return .terminateNow }
        quitArmed = true
        state.powerOff()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(PowerOnTransition.offDuration * 1000) + 40))
            quitAgain()
        }
        return .terminateCancel
    }

    /// loginwindow's quit Apple event carries `kAEQuitReason`; ⌘Q and our own
    /// re-terminate carry no Apple event at all.
    private static var isSystemQuit: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        let key = AEKeyword(kAEQuitReason)
        guard let reason = (event.attributeDescriptor(forKeyword: key)
                            ?? event.paramDescriptor(forKeyword: key))?.enumCodeValue
        else { return false }
        return [OSType(kAEQuitAll), OSType(kAEShutDown), OSType(kAERestart),
                OSType(kAELogOut), OSType(kAEReallyLogOut)].contains(reason)
    }
}
