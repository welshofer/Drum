import AppKit
import SwiftTerm
import Testing
@testable import Drum

@Suite(.serialized) @MainActor
final class TerminalKeyTests {
    private let session = TerminalSession { _, _ in }
    private let sent = SentBytes()
    private let window = NSPanel(contentRect: CGRect(x: 100, y: 100, width: 480, height: 240),
                                 styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)

    init() {
        window.isReleasedWhenClosed = false
        window.contentView = session.view
        session.view.terminalDelegate = sent
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(session.view)
    }

    isolated deinit {
        session.mirror.stop()
        window.contentView = nil
        window.close()
    }

    @Test func heldLettersRepeat() throws {
        let key = "ApplePressAndHoldEnabled"
        #expect(UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)[key] as? Bool == false)
        // Someone can want the accents in all apps, or use a layout where this key is no "e".
        guard !UserDefaults.standard.bool(forKey: key),
              ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(session.view.inputContext?.selectedKeyboardInputSource) else { return }
        let typed = try [false, true, true, true].map { isRepeat in
            sent.bytes = []
            // A real key event, because only for those does macOS offer accents.
            let press = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 14, keyDown: true))
            press.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
            window.sendEvent(try #require(NSEvent(cgEvent: press)))
            return sent.bytes
        }
        #expect(typed == Array(repeating: [UInt8(ascii: "e")], count: 4))
    }
}

@MainActor private final class SentBytes: NSObject, @MainActor TerminalViewDelegate {
    var bytes: [UInt8] = []
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) { bytes.append(contentsOf: data) }
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}
