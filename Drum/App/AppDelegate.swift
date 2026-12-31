import AppKit

/// Owns `AppState` and the windows; handles launch prep and the power-off on quit.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState(defaults: DrumBundle.settings)
    private(set) lazy var windows = TerminalWindows(state: state)
    private let dockBell = DockBell()
    private var quitArmed = false
    /// Tests replace these.
    var quitAgain: () -> Void = { NSApp.terminate(nil) }
    var mayEnd: (EndingPrograms) -> Bool = { question in
        NSApp.unhide(nil)
        NSApp.activate()
        return question.alert.runModal() == .alertFirstButtonReturn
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
        windows.open()
        DrumBundle.armSnapshots(state: state)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        state.audio.setActive(true)
    }

    func applicationWillResignActive(_ notification: Notification) {
        state.audio.setActive(false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        endShells()
        state.audio.setPoweredOn(false)
    }

    private func endShells() { state.tubes.forEach { $0.terminal.shutdown() } }

    // MARK: Windows

    /// Only the Settings window can be left without a terminal.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard windows.all.isEmpty else { return true }
        windows.open()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "New Window", action: #selector(openWindow), keyEquivalent: "").target = self
        return menu
    }

    @objc private func openWindow() {
        NSApp.activate()
        windows.open()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // MARK: Quitting

    /// ⌘Q plays the 300 ms power-off before the process goes away: the first
    /// request is cancelled, the transition runs, then terminate is asked
    /// again with `quitArmed` set. (`.terminateLater` is not used: AppKit then
    /// waits in a run-loop mode that never services the main-actor task.)
    ///
    /// A quit that comes from loginwindow (log out, restart, shut down) is
    /// answered at once: refusing it even briefly aborts the whole logout.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let programs = state.tubes.filter(\.terminal.foreground.isBusy).count
        if programs > 0, !mayEnd(EndingPrograms(count: programs, reason: .quit)) { return .terminateCancel }
        endShells()
        if quitArmed || !state.tubes.contains(where: \.isPoweredOn) || Self.isSystemQuit { return .terminateNow }
        quitArmed = true
        state.tubes.forEach(state.powerOff)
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
