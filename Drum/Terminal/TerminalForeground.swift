import Darwin
import Observation

/// Watches which program has the terminal, and with it the keyboard. The system
/// tells nobody when that changes, and it can without any output, as when a
/// second command follows on the same line. So look about once a second.
@MainActor @Observable
final class TerminalForeground {
    /// A program other than the shell is in front, and would end with the terminal.
    private(set) var isBusy = false
    /// What that program is called.
    private(set) var program: String?
    @ObservationIgnored private var watching: Task<Void, Never>?
    /// Called after another program came to the front.
    @ObservationIgnored var changed: () -> Void = {}
    /// Tests replace these.
    @ObservationIgnored var groupInFront: (Int32) -> pid_t = tcgetpgrp
    @ObservationIgnored var name: (pid_t) -> String = TerminalForeground.name(of:)

    /// These go on without a terminal, and can be picked up in the next one.
    private static let outlasting: Set = ["screen", "tmux"]
    private static let shells: Set = ["bash", "csh", "dash", "elvish", "fish", "ksh", "nu", "pwsh", "sh", "tcsh", "xonsh", "zsh"]

    /// - Parameter terminal: Drum's end of it.
    func watch(shell: pid_t, terminal: Int32) {
        stop()
        watching = Task { [weak self] in
            var shellsName: String?
            var before = (group: shell, program: "")
            while true {
                try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                // What a login script has put in its place by now is the shell to
                // Drum, whatever it is called.
                if shellsName == nil { shellsName = name(shell) }
                let group = groupInFront(terminal)
                let program = group > 0 ? name(group) : ""
                // `exec` puts another program in the shell's place.
                let isShell = group == shell && (program == shellsName || Self.shells.contains(program))
                let found = group > 0 && !isShell && !Self.outlasting.contains(program)
                if isBusy != found { isBusy = found }
                let other = isShell || program.isEmpty ? nil : program
                if self.program != other { self.program = other }
                if (group, program) != before { changed() }
                before = (group, program)
            }
        }
    }

    func stop() {
        watching?.cancel()
        watching = nil
        isBusy = false
        program = nil
    }

    isolated deinit { watching?.cancel() }

    nonisolated static func name(of process: pid_t) -> String {
        var name = [UInt8](repeating: 0, count: 256)
        let length = name.withUnsafeMutableBytes { proc_name(process, $0.baseAddress!, UInt32($0.count)) }
        return String(decoding: name.prefix(Int(max(length, 0))), as: UTF8.self)
    }
}
