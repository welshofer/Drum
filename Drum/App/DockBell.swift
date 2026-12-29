import AppKit

/// Shows a bell that rings while Drum is in the background: the Dock icon
/// bounces once and keeps a badge until Drum is active again.
@MainActor
final class DockBell {
    static let enabledKey = "drum.terminal.bellInDock"
    private let defaults: UserDefaults
    private let bounce: () -> Void
    private let setBadge: (String?) -> Void
    private var hasRung = false

    init(defaults: UserDefaults = .standard,
         bounce: @escaping () -> Void = { NSApp.requestUserAttention(.informationalRequest) },
         setBadge: @escaping (String?) -> Void = { NSApp.dockTile.badgeLabel = $0 }) {
        self.defaults = defaults
        self.bounce = bounce
        self.setBadge = setBadge
    }

    /// A program can ring thousands of times. Only the first one counts.
    func show(_ missed: Bool) {
        guard missed != hasRung else { return }
        hasRung = missed
        guard missed else { return setBadge(nil) }
        guard defaults.object(forKey: Self.enabledKey) as? Bool ?? true else { return }
        setBadge("•")
        bounce()
    }
}
