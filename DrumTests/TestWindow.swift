import AppKit
@testable import Drum

/// Nobody sees it, though macOS draws it like any other. Its views act as if it had
/// the keyboard. In truth that stays with whoever is working on this Mac, and so
/// does the mouse: what someone types or points at meanwhile would get into the
/// tests, and never reach the app it was meant for.
final class TestWindow: NSPanel {
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask.union(.nonactivatingPanel), backing: backing, defer: flag)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        stayUnseenInTests()
    }

    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { false }
    override func makeKeyAndOrderFront(_ sender: Any?) { orderFrontRegardless() }

    /// macOS lets clicks through to the windows below, but still reports the pointer
    /// when it comes and goes.
    override func sendEvent(_ event: NSEvent) {
        if ![.mouseEntered, .mouseExited, .cursorUpdate].contains(event.type) { super.sendEvent(event) }
    }
}

/// A name for the settings of one test. For any other, macOS leaves an empty file
/// in the Library forever, so this is one in the temporary folder.
func temporaryDomain(_ name: String) -> String {
    NSTemporaryDirectory() + "drum.\(name).\(UUID().uuidString)"
}

extension AppState {
    /// The login shell of whoever runs the tests has no part in them.
    func addTubeWithoutShell() -> Tube {
        let tube = addTube()
        tube.terminal.shutdown()
        return tube
    }
}
