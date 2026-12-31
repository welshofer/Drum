import Foundation

/// SwiftTerm 1.21.0 / 222bb3b's forkpty path forwards the raw waitpid status.
/// Recheck LocalProcess.processTerminated when updating the dependency: its
/// inactive Subprocess path instead forwards a decoded exit code.
enum TerminalWaitStatus {
    static func describe(_ status: Int32?) -> String {
        guard let status else { return "termination status unavailable" }
        let signal = status & 0x7f
        if signal == 0 { return "exit \((status >> 8) & 0xff)" }
        // Stop/continue states are outside this NOTE_EXIT callback's contract.
        if signal == 0x7f { return "nonterminal wait status" }
        return "signal \(signal)" + (status & 0x80 == 0 ? "" : " (core dumped)")
    }

    /// It ended by itself, whatever it had to say, and nobody killed it.
    static func isExit(_ status: Int32?) -> Bool { status.map { $0 & 0x7f == 0 } ?? false }
}
