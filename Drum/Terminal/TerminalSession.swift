import AppKit
import Observation
import SwiftTerm

/// Owns the one SwiftTerm view, the shell inside it, and the mirror of it.
///
/// The view is created once and handed to SwiftUI by `TerminalView`; SwiftUI
/// may tear its host down and rebuild it (power cycle) but the
/// `LocalProcessTerminalView` and its PTY live here and survive that.
///
/// This is the one place the SwiftTerm delegate API lands. Its callbacks are
/// `@MainActor`, so no queue hopping is needed on this side.
@MainActor @Observable
final class TerminalSession {
    let view: DrumTerminalView
    let mirror = TerminalMirror()

    private(set) var title = "Drum"
    private(set) var isRunning = false
    private(set) var launchError: String?
    private(set) var launchFailures = 0
    private(set) var reportedDirectory: String?
    var restartDirectory: String {
        if let reportedDirectory, TerminalWorkingDirectory.isDirectory(reportedDirectory) {
            return reportedDirectory
        }
        return NSHomeDirectory()
    }
    static let maxLaunchFailures = 4
    var canRetryLaunch: Bool { !isShuttingDown && launchError != nil && launchFailures < Self.maxLaunchFailures }
    @ObservationIgnored private let launch: @MainActor (DrumTerminalView, String) -> Void
    @ObservationIgnored var terminateProcess: @MainActor (DrumTerminalView) -> Void = { $0.terminate() }
    /// What `TerminalTheme.apply` last applied; lives here, not in the host
    /// view, because the host may be rebuilt while the terminal survives.
    @ObservationIgnored var appliedTheme: TerminalTheme?
    /// Rows whose contents just changed, with arrival time — feeds `GlowOverlay`.
    private(set) var flashes: [Int: Date] = [:]

    static let flashDuration: TimeInterval = 0.08
    /// A shell that keeps dying is not restarted forever.
    static let maxRestarts = 5
    static let restartWindow: TimeInterval = 60

    @ObservationIgnored private var cleanup: Task<Void, Never>?
    @ObservationIgnored private var restarts: [Date] = []
    @ObservationIgnored private var restart: Task<Void, Never>?
    @ObservationIgnored private var lastOutput: ContinuousClock.Instant?
    private(set) var isShuttingDown = false
    @ObservationIgnored private let restartDelay: Duration

    init(defaults: UserDefaults = .standard,
         restartDelay: Duration = .milliseconds(600),
         launch: @escaping @MainActor (DrumTerminalView, String) -> Void = { launchShell($0, directory: $1) }) {
        self.launch = launch
        self.restartDelay = restartDelay
        view = DrumTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        view.session = self
        view.processDelegate = self
        view.optionAsMetaKey = true
        view.allowMouseReporting = true
        view.registerForDraggedTypes([.fileURL, .string])
        // Without this SwiftTerm never calls `rangeChanged`, and nothing
        // downstream (mirror refresh on output, glow) would ever fire.
        view.notifyUpdateChanges = true
        TerminalClipboardPolicy.install(on: view.getTerminal(), defaults: defaults)
    }

    // MARK: Shell

    /// The user's login shell from the password database, falling back to `$SHELL`, then zsh.
    static var loginShell: String {
        if let pw = getpwuid(getuid()), let shell = pw.pointee.pw_shell {
            let s = String(cString: shell)
            if !s.isEmpty { return s }
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    /// The whole inherited environment (SSH agent, locale, TMPDIR and all),
    /// with the terminal's own identity on top.
    static func environment(
        shell: String,
        version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    ) -> [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["SHELL"] = shell
        env["TERM_PROGRAM"] = "Drum"
        env["TERM_PROGRAM_VERSION"] = version
        if env["LANG"] == nil { env["LANG"] = languageSetting(for: Locale.preferredLanguages.first ?? "", region: Locale.current.region?.identifier) }
        return env.map { "\($0.key)=\($0.value)" }
    }

    /// The first language in System Settings, if the system has a locale for
    /// it. An app opened from the Finder gets no `LANG`.
    static func languageSetting(for language: String, region: String?) -> String {
        let components = Locale.Language.Components(identifier: language)
        guard let code = components.languageCode?.identifier, let region = components.region?.identifier ?? region else { return "en_US.UTF-8" }
        // Serbian comes in two scripts, and the plain locale is the Cyrillic one.
        for script in components.script == .latin ? ["@latin", ""] : [""] {
            let name = "\(code)_\(region).UTF-8\(script)"
            guard let locale = newlocale(LC_CTYPE_MASK, name, nil) else { continue }
            freelocale(locale)
            return name
        }
        return "en_US.UTF-8"
    }

    func startIfNeeded() {
        guard !isShuttingDown, !isRunning, launchError == nil, restart == nil else { return }
        launch(view, restartDirectory)
        isRunning = view.process.running
        if isRunning {
            launchFailures = 0
        } else {
            launchFailures += 1
            launchError = "Unable to start the shell. Check available system resources."
            let retry = canRetryLaunch ? " Use Tube → Retry Shell (⌘⇧R)." : " Reopen Drum to try again."
            view.feed(text: "\r\n[shell launch failed.\(retry)]\r\n")
        }
    }

    func retryLaunch() {
        guard !isShuttingDown, canRetryLaunch else { return }
        launchError = nil
        startIfNeeded()
    }

    /// A login shell can disappear, for example when Homebrew removes it. Say
    /// so and use the system's, or there would be no terminal to repair it from.
    static func launchShell(_ view: DrumTerminalView, directory: String, shell login: String = loginShell) {
        var isFolder: ObjCBool = false
        let files = FileManager.default
        let canRun = files.fileExists(atPath: login, isDirectory: &isFolder) && !isFolder.boolValue && files.isExecutableFile(atPath: login)
        let shell = canRun ? login : "/bin/zsh"
        if !canRun { view.feed(text: "[\(login) is not a program that can run; using \(shell)]\r\n") }
        view.startProcess(executable: shell,
                          args: ["-l"],
                          environment: Self.environment(shell: shell),
                          execName: "-" + (shell as NSString).lastPathComponent,
                          currentDirectory: directory)
    }

    /// Application quit owns cancellation and termination; a host rebuild or
    /// cosmetic power cycle must never shut down the long-lived shell.
    func shutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        restart?.cancel()
        restart = nil
        cleanup?.cancel()
        cleanup = nil
        mirror.stop()
        // SwiftTerm retains shellPid after waitpid reaps it. Only a process
        // still owned by this session may be signalled; an old PID can be reused.
        if isRunning { terminateProcess(view) }
        isRunning = false
    }

    isolated deinit { restart?.cancel(); cleanup?.cancel() }

    /// Drops the history and the screen above the line being typed, which moves
    /// to the top. The program is not told: shells find their line by where the
    /// cursor is in it, not by where it is on the screen. Nothing is fed to the
    /// parser either. It would obey a program's margins, and could be in the
    /// middle of a sequence that is still arriving.
    func clearToStart() {
        let terminal = view.getTerminal()
        let buffer = terminal.buffer
        guard !terminal.isCurrentBufferAlternate else { return }
        view.clearSearch() // And the selection.
        view.scroll(toPosition: 1)
        var lines: [BufferLine] = []
        while let line = terminal.bufferLine(atRow: lines.count) { lines.append(line) }
        let screen = lines.count - terminal.rows
        // A line that wraps is one line to the shell, even if it began in the history.
        var start = min(screen + buffer.y, lines.count - 1)
        while start > 0, lines[start].isWrapped { start -= 1 }
        // Scroll the rows above it into the history, whatever part of the screen
        // the program has set aside.
        let above = max(start - screen, 0)
        let (savedRow, scrollback) = (buffer.savedY, terminal.options.scrollback)
        // With room for all of them, SwiftTerm adds new rows at the bottom. It
        // would otherwise reuse old ones, which keep their double width.
        terminal.changeScrollback(screen + above)
        let (top, bottom, left, right) = (buffer.scrollTop, buffer.scrollBottom, buffer.marginLeft, buffer.marginRight)
        (buffer.scrollTop, buffer.scrollBottom, buffer.marginLeft, buffer.marginRight) = (0, terminal.rows - 1, 0, terminal.cols - 1)
        for _ in 0..<above { terminal.scroll() }
        (buffer.scrollTop, buffer.scrollBottom, buffer.marginLeft, buffer.marginRight) = (top, bottom, left, right)
        // A shorter history drops its oldest lines. SwiftTerm then also moves the
        // cursor that the program saved, though that is a place on the screen.
        terminal.changeScrollback(max(screen - start, 0))
        buffer.y -= above
        buffer.savedY = max(savedRow - above, 0)
        view.changeScrollback(scrollback)
    }

    // MARK: Change tracking (glow)

    func setCRTEnabled(_ enabled: Bool) {
        mirror.setEnabled(enabled)
        if !enabled {
            cleanup?.cancel()
            cleanup = nil
            if !flashes.isEmpty { flashes.removeAll() }
        }
    }

    func noteChanged(rows: ClosedRange<Int>) {
        guard mirror.isEnabled, mirror.isVisible, !mirror.isLiveResizing else { return }
        let now = Date()
        var updated = flashes
        for row in rows {
            updated[row] = now
        }
        flashes = updated
        scheduleCleanup()
    }

    private func scheduleCleanup() {
        guard cleanup == nil else { return }
        cleanup = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(Self.flashDuration * 1000) + 40))
            guard let self, !Task.isCancelled else { return }
            cleanup = nil
            let cutoff = Date().addingTimeInterval(-Self.flashDuration)
            flashes = flashes.filter { $0.value > cutoff }
            if !flashes.isEmpty { scheduleCleanup() }
        }
    }
}

/// Isolated conformance (SE-0470): SwiftTerm 1.20 declares this protocol
/// without an actor, but every call into it comes from the view on the main
/// actor, so the conformance is main-actor-only and the compiler enforces it.
extension TerminalSession: @MainActor LocalProcessTerminalViewDelegate {
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        mirror.markDirty()
    }

    /// Shown by `RootView` via `navigationTitle`.
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        self.title = title.isEmpty ? "Drum" : title
    }

    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {
        reportedDirectory = TerminalWorkingDirectory.localPath(directory)
    }

    /// The shell went away (exit, ⌃D). Say so on the tube and start a fresh
    /// one, unless it keeps dying, in which case stop and say that instead.
    func processTerminated(source: SwiftTerm.TerminalView, exitCode: Int32?) {
        isRunning = false
        restart?.cancel()
        restart = nil
        guard !isShuttingDown else { return }
        let status = TerminalWaitStatus.describe(exitCode)
        let now = Date()
        restarts = restarts.filter { now.timeIntervalSince($0) < Self.restartWindow } + [now]
        let restarting = restarts.count <= Self.maxRestarts
        let notice = restarting
            ? "\u{1B}[2m[shell exited (\(status))] restarting…"
            : "\u{1B}[1m[shell exited (\(status)) \(Self.maxRestarts) times in a minute; not restarting. ⌘R to try again]"
        let delay = restartDelay
        restart = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            await self?.waitForQuietOutput()
            guard !Task.isCancelled, let self, !isShuttingDown else { return }
            restart = nil
            resetProgramModes()
            view.feed(text: "\r\n\(notice)\u{1B}[0m\r\n")
            if restarting { startIfNeeded() }
        }
    }

    func noteOutput() {
        lastOutput = .now
    }

    /// A shell's last output can arrive after its exit, and must land on the
    /// screen it was written for. Wait until two sleeps in a row pass without
    /// any: output queued behind the first wake-up gets in during the second.
    /// A background job that keeps writing cannot hold up the next shell for
    /// good. SwiftTerm does not say which process output came from, so such a
    /// job can still draw afterwards.
    private func waitForQuietOutput() async {
        let deadline = ContinuousClock.now + .seconds(3)
        var quietSleeps = 0
        while quietSleeps < 2, !Task.isCancelled, .now < deadline {
            let before = lastOutput
            try? await Task.sleep(for: .milliseconds(50))
            quietSleeps = lastOutput == before ? quietSleeps + 1 : 0
        }
    }

    /// The next shell inherits this terminal, and a program that died never
    /// switched its modes off. Clear them; keep the screen and scrollback.
    private func resetProgramModes() {
        let terminal = view.getTerminal()
        // Cancel a sequence cut off halfway, or it would swallow the next one.
        // A cut-off device string would still wait for another one's end, so
        // replace it with a whole query. No process is running to be answered.
        view.feed(text: "\u{1A}\u{1B}P$qm\u{1B}\\")
        if terminal.isCurrentBufferAlternate { view.feed(text: "\u{1B}[?1049l") }
        // Both screens' keyboard modes, margins, character sets, reverse video,
        // mouse and paste. It leaves mouse encoding, focus reports, synchronized
        // output and the cursor, which the soft reset shows again.
        terminal.setup(isReset: false)
        view.feed(text: "\u{1B}[?1004;1006;2026l\u{1B}[0 q\u{1B}[!p")
        // The restored cursor can sit above existing text. Continue below it.
        var lines: [BufferLine] = []
        while let line = terminal.bufferLine(atRow: lines.count) { lines.append(line) }
        let screen = Array(lines.suffix(terminal.rows))
        if let last = screen.lastIndex(where: { $0.getTrimmedLength() > 0 }), last > terminal.buffer.y {
            view.feed(text: "\u{1B}[\(last + 1)H")
        }
    }
}
