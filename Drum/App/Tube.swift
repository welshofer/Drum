import Foundation
import Observation
import SwiftUI

/// A terminal with its own shell and power switch, in a window or a tab of its
/// own. Settings are the same for all of them.
@MainActor @Observable
final class Tube {
    let terminal: TerminalSession
    /// Drives the power-on/off transition on the root view.
    fileprivate(set) var isPoweredOn = false
    /// Goes up with each power cycle, so that an older one does not end a newer.
    @ObservationIgnored fileprivate var powerCycle = 0

    fileprivate init(terminal: TerminalSession) { self.terminal = terminal }
}

extension AppState {
    /// Another terminal. Its shell starts in the folder of the one in front.
    func addTube() -> Tube {
        let tube = Tube(terminal: makeTerminal(current?.terminal.folder))
        tube.terminal.view.soundEvents = audio
        configure(tube)
        tubes.append(tube)
        if current == nil { current = tube }
        return tube
    }

    /// Ends its shell and what runs in it.
    func remove(_ tube: Tube) {
        tube.terminal.shutdown()
        tubes.removeAll { $0 === tube }
        if current === tube { current = tubes.last }
        audio.setPoweredOn(tubes.contains(where: \.isPoweredOn))
    }

    /// What the settings mean for a terminal, apart from its looks.
    func configure(_ tube: Tube) {
        let view = tube.terminal.view
        view.scrollback = scrollback
        view.optionSendsMeta = optionAsMeta
        view.keyClicksEnabled = sound.keyClick.enabled && sound.gain(for: .keyClick) > 0
    }

    // MARK: Power

    func powerOn(_ tube: Tube) {
        guard !tube.isPoweredOn else { return }
        withAnimation { tube.isPoweredOn = true }
        audio.setPoweredOn(true)
    }

    /// The room is quiet once the last one is off.
    func powerOff(_ tube: Tube) {
        withAnimation { tube.isPoweredOn = false }
        audio.setPoweredOn(tubes.contains(where: \.isPoweredOn))
    }

    /// ⌘R: 300 ms off, then 700 ms on.
    func cyclePower(_ tube: Tube) {
        tube.powerCycle += 1
        let cycle = tube.powerCycle
        powerOff(tube)
        Task {
            try? await Task.sleep(for: .milliseconds(Int(PowerOnTransition.offDuration * 1000) + 60))
            guard cycle == tube.powerCycle, tubes.contains(where: { $0 === tube }) else { return }
            let others = tubes.contains(where: \.isPoweredOn)
            powerOn(tube)
            if others { audio.playBootTone() }
        }
    }
}
