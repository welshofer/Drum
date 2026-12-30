// Measures two builds of Drum the same way: size, launch, output, memory and processor time.
//
//   compare measure OUT NAME=App.app NAME=App.app ... [rounds]
//   compare stalls App.app TIMES
//
// Works on renamed copies of the apps with settings of their own, so an installed Drum and its
// settings are left alone. The apps' login shell runs this same program as `compare load`, which
// types nothing and answers the measuring side through two pipes.
import AppKit
import Darwin

struct Failure: Error, CustomStringConvertible { let description: String }

func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

// MARK: Inside the terminal

/// The longest wait for one piece of output to be taken, and where in the output it was.
var longest = (wait: 0.0, at: 0)

func put(_ bytes: [UInt8]) {
    var sent = 0
    while sent < bytes.count {
        let start = now()
        defer { if now() - start > longest.wait { longest = (now() - start, sent) } }
        let n = bytes[sent...].withUnsafeBytes { write(1, $0.baseAddress, min($0.count, 65_536)) }
        if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; exit(1) }
        sent += n
    }
}
func put(_ text: String) { put(Array(text.utf8)) }

/// Asks for the cursor position and waits for the answer, which comes after everything before it was handled.
func drain() {
    put("\u{1b}[6n")
    var byte: UInt8 = 0
    while read(0, &byte, 1) == 1 { if byte == UInt8(ascii: "R") { return } }
    exit(1)
}

func plainText(_ size: Int) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(size + 200)
    var n = 0
    while out.count < size {
        n += 1
        let name = String(repeating: "abcdefghijklmnopqrstuvwxyz", count: 2).dropFirst(n % 26).prefix(8 + n % 37)
        out += Array("-rw-r--r--  1 user  staff  \(n * 7919 % 10_000_000)  Dec 29 14:\(10 + n % 50)  \(name).txt\r\n".utf8)
    }
    return out
}

func colourText(_ size: Int) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(size + 400)
    var n = 0
    while out.count < size {
        n += 1
        out += Array("\u{1b}[38;2;\(n % 256);\(n * 3 % 256);\(n * 7 % 256)merror\u{1b}[0m \u{1b}[1;4\(n % 8)mline \(n)\u{1b}[0m \u{1b}[3;38;5;\(n % 256)mcafé 日本語 ┌─┐ ✓\u{1b}[0m \u{1b}[4mplain words after it\u{1b}[24m\r\n".utf8)
    }
    return out
}

func dashboard(_ frame: Int, rows: Int, columns: Int) -> String {
    var out = "\u{1b}[H"
    for row in 0..<max(rows - 1, 1) {
        let filled = (frame * (row + 3) / 2) % max(columns - 24, 1)
        out += "\u{1b}[1mcpu \(row)\u{1b}[0m\t\u{1b}[3\(1 + row % 6)m" + String(repeating: "|", count: filled) + "\u{1b}[0m \(frame * 31 % 1000)\u{1b}[K\r\n"
    }
    return out
}

func load(_ folder: String) -> Never {
    let commands = fopen(folder + "/commands", "r")!, answers = fopen(folder + "/answers", "w")!
    func answer(_ text: String) { fputs(text + "\n", answers); fflush(answers) }
    let started = now()
    var mode = termios()
    tcgetattr(0, &mode)
    cfmakeraw(&mode)
    tcsetattr(0, TCSANOW, &mode)
    put("$ ")
    drain()
    var size = winsize()
    _ = ioctl(0, TIOCGWINSZ, &size)
    answer("\(started) \(now())")
    while let line = readLine(from: commands) {
        let parts = line.split(separator: " ").map(String.init)
        _ = ioctl(0, TIOCGWINSZ, &size)
        switch parts[0] {
        case "plain", "colour":
            let text = parts[0] == "plain" ? plainText(Int(parts[1])!) : colourText(Int(parts[1])!)
            longest = (0, 0)
            let start = now()
            put(text)
            let sent = now(), wait = longest
            drain()
            let end = now()
            put("$ ")
            answer("\(end - start) \(size.ws_col) \(size.ws_row) \(wait.wait) \(wait.at) \(end - sent)")
        case "dashboard":
            let start = now(), seconds = Double(parts[1])!
            var frame = 0
            put("\u{1b}[2J")
            while now() - start < seconds {
                put(dashboard(frame, rows: Int(size.ws_row), columns: Int(size.ws_col)))
                frame += 1
                let wait = start + Double(frame) / 30 - now()
                if wait > 0 { usleep(UInt32(wait * 1e6)) }
            }
            drain()
            put("$ ")
            answer("\(frame)")
        default: exit(0)
        }
    }
    exit(0)
}

func readLine(from file: UnsafeMutablePointer<FILE>) -> String? {
    var buffer = [CChar](repeating: 0, count: 4096)
    guard fgets(&buffer, Int32(buffer.count), file) != nil else { return nil }
    return String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: Measuring

struct Usage { var cpu: Double, footprint: Double, peak: Double }

let ticks: Double = { var t = mach_timebase_info(); mach_timebase_info(&t); return Double(t.numer) / Double(t.denom) / 1e9 }()

func usage(_ pid: pid_t) throws -> Usage {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard result == 0 else { throw Failure(description: "process \(pid) has gone") }
    return Usage(cpu: Double(info.ri_user_time + info.ri_system_time) * ticks, footprint: Double(info.ri_phys_footprint) / 1_048_576,
                 peak: Double(info.ri_lifetime_max_phys_footprint) / 1_048_576)
}

@discardableResult
func run(_ tool: String, _ arguments: [String], quiet: Bool = false) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    if quiet { process.standardError = FileHandle.nullDevice }
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 || quiet else { throw Failure(description: "\(tool) \(arguments) failed") }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The window server draws for every app; its share shows work an app hands over.
let windowServer = (try? run("/usr/bin/pgrep", ["-x", "WindowServer"], quiet: true)) ?? ""
func windowServerTime() -> Double {
    guard !windowServer.isEmpty, let text = try? run("/bin/ps", ["-o", "time=", "-p", windowServer], quiet: true) else { return 0 }
    return text.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
}

func windowSize(_ pid: pid_t) -> (Double, Double)? {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in windows where w[kCGWindowOwnerPID as String] as? pid_t == pid {
        if let b = w[kCGWindowBounds as String] as? [String: Double], let wide = b["Width"], let high = b["Height"], high > 200 { return (wide, high) }
    }
    return nil
}

func bytes(of folder: URL) -> [(String, Int)] {
    let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])!
    return files.compactMap { item in
        let url = item as! URL
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { return nil }
        return (url.path.replacingOccurrences(of: folder.path + "/", with: ""), values.fileSize ?? 0)
    }
}

final class Session {
    let app: NSRunningApplication
    let commands: UnsafeMutablePointer<FILE>, answers: UnsafeMutablePointer<FILE>
    let shell: Double, answering: Double, window: Double
    var pid: pid_t { app.processIdentifier }

    init(_ bundle: URL, folder: URL, settings: [String: String]) async throws {
        let toShell = folder.path + "/commands", fromShell = folder.path + "/answers"
        for pipe in [toShell, fromShell] { unlink(pipe); mkfifo(pipe, 0o600) }
        // Open for both directions, so neither side waits for the other to open its end.
        commands = fdopen(open(toShell, O_RDWR), "w")
        answers = fdopen(open(fromShell, O_RDWR), "r")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        // Settings given at launch win over saved ones, and both apps read theirs under the same names.
        configuration.arguments = settings.flatMap { ["-drum." + $0, "<" + $1.utf8.map { String(format: "%02x", $0) }.joined() + ">"] }
        configuration.environment = ["HOME": folder.path, "ZDOTDIR": folder.path]
        let start = now()
        let opened = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
        app = opened
        var seen = 0.0
        while now() - start < 20 {
            if windowSize(opened.processIdentifier) != nil { seen = now() - start; break }
            usleep(1000)
        }
        window = seen
        // The window can come up before the shell or after it; the shell's times are its own.
        alarm(60)
        guard let line = readLine(from: answers) else { throw Failure(description: "no answer from the shell") }
        alarm(0)
        let parts = line.split(separator: " ").compactMap { Double($0) }
        (shell, answering) = (parts[0] - start, parts[1] - start)
        guard seen > 0 else { throw Failure(description: "no window from \(bundle.lastPathComponent)") }
    }

    func ask(_ command: String) throws -> [Double] {
        fputs(command + "\n", commands)
        fflush(commands)
        alarm(180)
        defer { alarm(0) }
        guard let line = readLine(from: answers) else { throw Failure(description: "no answer to \(command)") }
        return line.split(separator: " ").compactMap { Double($0) }
    }

    /// Percent of one core, for the app and for the window server, while `work` runs.
    func busy(_ work: () async throws -> Void) async throws -> (Double, Double) {
        let start = now(), before = try usage(pid), server = windowServerTime()
        try await work()
        let after = try usage(pid), serverAfter = windowServerTime(), time = now() - start
        return ((after.cpu - before.cpu) / time * 100, (serverAfter - server) / time * 100)
    }

    func end() async throws {
        app.forceTerminate()
        while !app.isTerminated && kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        fclose(commands)
        fclose(answers)
        try await Task.sleep(for: .seconds(1))
    }
}

struct Samples {
    var order: [String] = [], values: [String: [String: [Double]]] = [:]
    mutating func add(_ measure: String, _ app: String, _ value: Double) {
        if values[measure] == nil { order.append(measure); values[measure] = [:] }
        values[measure]![app, default: []].append((value * 1000).rounded() / 1000)
    }
}

/// With DRUM_COMPARE_DETAILS set, where the memory goes is printed too.
let details = ProcessInfo.processInfo.environment["DRUM_COMPARE_DETAILS"] != nil

extension Samples {
    /// Some of an app's drawing is done for it by the window server, so the two are also added up.
    mutating func cpu(_ when: String, _ name: String, _ app: Double, _ server: Double) {
        add("CPU, \(when), app and window server, %", name, app + server)
        add("CPU, \(when), app alone, %", name, app)
    }
}

func rest(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

func measureOnce(_ name: String, _ bundle: URL, _ folder: URL, into samples: inout Samples) async throws {
    let short = "500", long = "10000"
    var s = try await Session(bundle, folder: folder, settings: ["crt.v3": "{}", "scrollback": short])
    try await rest(4)
    let size = windowSize(s.pid) ?? (0, 0)
    samples.add("Window width, points", name, size.0)
    samples.add("Window height, points", name, size.1)
    samples.add("Memory after launch, MB", name, try usage(s.pid).footprint)
    if details { print("\n== \(name) after launch\n" + (try run("/usr/bin/footprint", ["\(s.pid)"], quiet: true))) }
    var (app, server) = try await s.busy { try await rest(6) }
    samples.cpu("at a prompt with wobble", name, app, server)
    (app, server) = try await s.busy { _ = try s.ask("dashboard 6") }
    samples.cpu("30 full screens a second with wobble", name, app, server)
    let before = try usage(s.pid).cpu
    // Asked now, because a window can still be settling when the shell starts.
    let plain = try s.ask("plain 16000000")
    samples.add("Plain output, 16 MB, s", name, plain[0])
    samples.add("Processor time for that, s", name, try usage(s.pid).cpu - before)
    samples.add("Columns", name, plain[1])
    samples.add("Rows", name, plain[2])
    samples.add("Coloured output, 8 MB, s", name, try s.ask("colour 8000000")[0])
    try await rest(3)
    samples.add("Memory after output, 500 lines kept, MB", name, try usage(s.pid).footprint)
    samples.add("Most memory used, 500 lines kept, MB", name, try usage(s.pid).peak)
    if details { print("\n== \(name) after output\n" + (try run("/usr/bin/footprint", ["\(s.pid)"], quiet: true))) }
    try await s.end()

    s = try await Session(bundle, folder: folder, settings: ["crt.v3": "{\"animated\":false}", "scrollback": long])
    try await rest(4)
    (app, server) = try await s.busy { try await rest(6) }
    samples.cpu("at a prompt without wobble", name, app, server)
    samples.add("Plain output, 16 MB, 10,000 lines kept, s", name, try s.ask("plain 16000000")[0])
    _ = try s.ask("colour 8000000")
    try await rest(3)
    samples.add("Memory after output, 10,000 lines kept, MB", name, try usage(s.pid).footprint)
    samples.add("Most memory used, 10,000 lines kept, MB", name, try usage(s.pid).peak)
    try await s.end()

    s = try await Session(bundle, folder: folder, settings: ["crt.v3": "{\"enabled\":false}", "scrollback": short])
    try await rest(4)
    samples.add("Memory after launch, CRT off, MB", name, try usage(s.pid).footprint)
    (app, server) = try await s.busy { try await rest(6) }
    samples.cpu("at a prompt with CRT off", name, app, server)
    samples.add("Plain output, 16 MB, CRT off, s", name, try s.ask("plain 16000000")[0])
    try await s.end()
}

func median(_ v: [Double]) -> Double { let s = v.sorted(); return s.isEmpty ? 0 : (s[(s.count - 1) / 2] + s[s.count / 2]) / 2 }
func short(_ v: Double) -> String { v >= 100 ? String(format: "%.0f", v) : v >= 10 ? String(format: "%.1f", v) : String(format: "%.2f", v) }

/// Whichever shell the app starts there becomes the side of this program that writes.
func startup(in folder: URL) throws {
    let me = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
    for file in [".zprofile", ".bash_profile"] {
        try "exec '\(me)' load '\(folder.path)'\n".write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }
}

func measure(_ arguments: [String]) async throws {
    let out = URL(fileURLWithPath: arguments[0])
    let rounds = arguments.last.flatMap(Int.init) ?? 5
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drum-compare-\(getpid())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try startup(in: folder)

    var apps: [(String, URL)] = [], size: [String: Any] = [:], table = ""
    for pair in arguments.dropFirst() where pair.contains("=") {
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init), name = parts[0]
        let copy = folder.appendingPathComponent("\(name).app")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: parts[1]), to: copy)
        let files = bytes(of: copy.resolvingSymlinksInPath()), program = "Contents/MacOS/" + (Bundle(url: copy)!.executableURL!.lastPathComponent)
        let stripped = folder.appendingPathComponent("stripped-\(name)").path
        try run("/usr/bin/strip", ["-x", "-o", stripped, copy.appendingPathComponent(program).path], quiet: true)
        let small = (try? FileManager.default.attributesOfItem(atPath: stripped)[.size] as? Int) ?? 0
        let total = files.reduce(0) { $0 + $1.1 }, binary = files.first { $0.0.hasSuffix(program) }?.1 ?? 0
        size[name] = ["app": total, "program": binary, "program_without_local_symbols": small, "files": Dictionary(uniqueKeysWithValues: files)] as [String: Any]
        table += "| \(name) | \(total) | \(binary) | \(small) |\n"
        try run("/usr/bin/plutil", ["-replace", "CFBundleIdentifier", "-string", "com.welshofer.Drum.Compare.\(name)", copy.path + "/Contents/Info.plist"])
        try run("/usr/bin/codesign", ["--force", "--sign", "-", copy.path])
        apps.append((name, copy))
    }

    var first = Samples(), samples = Samples()
    for (name, bundle) in apps {
        let s = try await Session(bundle, folder: folder, settings: ["crt.v3": "{}"])
        first.add("window", name, s.window)
        try await s.end()
    }
    for n in 0..<rounds {
        // Taking turns at going first evens out whatever drifts.
        for _ in 0..<4 {
            for (name, bundle) in n % 2 == 0 ? apps : apps.reversed() {
                let s = try await Session(bundle, folder: folder, settings: ["crt.v3": "{}"])
                samples.add("Launch: window on screen, s", name, s.window)
                samples.add("Launch: terminal answering, s", name, s.answering)
                try await s.end()
            }
        }
        for (name, bundle) in n % 2 == 0 ? apps : apps.reversed() {
            try await measureOnce(name, bundle, folder, into: &samples)
            print("round \(n + 1) of \(rounds): \(name) done")
            fflush(stdout)
        }
    }

    let names = apps.map(\.0)
    var text = "| App | Whole app, bytes | Program, bytes | Program without local symbols, bytes |\n| --- | ---: | ---: | ---: |\n" + table
    text += "\n| Median of \(rounds) (lowest to highest) | " + names.joined(separator: " | ") + " |\n| --- |" + names.map { _ in " ---: |" }.joined() + "\n"
    for measure in samples.order {
        text += "| \(measure) |" + names.map { name in
            let v = samples.values[measure]![name] ?? []
            return " \(short(median(v))) (\(short(v.min() ?? 0)) to \(short(v.max() ?? 0))) |"
        }.joined() + "\n"
    }
    text += "\nVery first launch, window on screen: " + names.map { "\($0) \(short(first.values["window"]![$0]![0])) s" }.joined(separator: ", ") + ".\n"
    let system = ["machine": try run("/usr/sbin/sysctl", ["-n", "hw.model"]), "chip": try run("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"]),
                  "cores": try run("/usr/sbin/sysctl", ["-n", "hw.ncpu"]), "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
                  "reduce_motion": "\(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)",
                  "display_scale": "\(NSScreen.main?.backingScaleFactor ?? 0)", "display_hz": "\(NSScreen.main?.maximumFramesPerSecond ?? 0)"]
    let all: [String: Any] = ["system": system, "size": size, "first_launch": first.values["window"]!, "samples": samples.values]
    try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]).write(to: out.appendingPathComponent("samples.json"))
    try text.write(to: out.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
    print(text)
    print(String(decoding: try JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]), as: UTF8.self))
}

/// Sends the same output over and over, and says what the app was doing whenever it stood still.
func stalls(_ arguments: [String]) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drum-stalls-\(getpid())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try startup(in: folder)
    let s = try await Session(URL(fileURLWithPath: arguments[0]), folder: folder, settings: ["crt.v3": "{}"])
    try await rest(3)
    var times: [Double] = []
    for _ in 0..<(Int(arguments[1]) ?? 50) {
        let watch = Task.detached { [pid = s.pid] in
            try await Task.sleep(for: .milliseconds(500))
            let before = try usage(pid).cpu
            try await Task.sleep(for: .milliseconds(200))
            print("cpu while it stood still: \(Int((try usage(pid).cpu - before) / 0.2 * 100))%")
            let text = try run("/usr/bin/sample", ["\(pid)", "1", "-mayDie"], quiet: true)
            print(text.components(separatedBy: "Call graph:").last!.split(separator: "\n").prefix(130).map { $0.prefix(210) }.joined(separator: "\n"))
        }
        let got = try s.ask("colour 8000000")
        times.append(got[0])
        if got[0] > 0.6 { print("took \(short(got[0])) s: longest wait \(short(got[3])) s at byte \(Int(got[4])), last answer after \(short(got[5])) s") }
        watch.cancel()
        _ = try? await watch.value
    }
    print("times: " + times.map(short).joined(separator: " "))
    try await s.end()
}

@main struct Compare {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.count == 2, arguments[0] == "load" { load(arguments[1]) }
        if arguments.count == 3, arguments[0] == "stalls" {
            do { try await stalls(Array(arguments.dropFirst())) } catch { print("compare: \(error)"); exit(1) }
            return
        }
        guard arguments.count >= 3, arguments[0] == "measure" else {
            print("usage: compare measure OUT NAME=App.app [NAME=App.app ...] [rounds]\n       compare stalls App.app TIMES")
            exit(2)
        }
        do { try await measure(Array(arguments.dropFirst())) } catch {
            fputs("compare: \(error)\n", stderr)
            exit(1)
        }
    }
}
