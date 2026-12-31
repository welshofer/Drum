import SwiftUI

/// The terminal windows are AppKit's, see `TerminalWindows`.
@main
struct DrumApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // Tests need no icon in the Dock. Later, it would show for a moment.
        if DrumBundle.isTesting { NSApplication.shared.setActivationPolicy(.accessory) }
    }

    var body: some Scene {
        Settings {
            SettingsView()
                .environment(delegate.state)
        }
        .defaultSize(width: 500, height: 748)
        .commands { DrumCommands(state: delegate.state, windows: delegate.windows) }
    }
}
