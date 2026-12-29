import Foundation
import Synchronization

/// OSC 7 is untrusted process output, and remote locations cannot select a local
/// folder. The folder itself is checked right before a shell starts there.
enum TerminalWorkingDirectory {
    static func localPath(_ report: String?) -> String? {
        guard let report, let url = URL(string: report), url.isFileURL,
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, url.path.hasPrefix("/") else { return nil }
        let host = url.host?.lowercased() ?? ""
        let localHosts = ["", "localhost", shellHostName, ProcessInfo.processInfo.hostName.lowercased()]
        return localHosts.contains(host) ? url.path : nil
    }

    /// The name shells put in their reports. Foundation's can be a different,
    /// Bonjour name, and then every local report would look remote.
    private static var shellHostName: String {
        var name = [UInt8](repeating: 0, count: Int(MAXHOSTNAMELEN))
        let result = name.withUnsafeMutableBytes { gethostname($0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count) }
        return result == 0 ? String(decoding: name.prefix { $0 != 0 }, as: UTF8.self).lowercased() : ""
    }

    /// Questions that still wait for a file system. A network volume that
    /// stopped responding keeps their threads for good, so there is a limit.
    private static let waiting = Mutex(0)
    static let mostWaiting = 8

    /// Asks on a thread of its own, because neither the main actor nor Swift's
    /// few shared threads may wait for such a volume. No answer in time is nil,
    /// and so is cancelling.
    static func answer<T: Sendable>(within limit: Duration? = nil, _ question: @escaping @Sendable () -> T?) async -> T? {
        let mayAsk = waiting.withLock { count in
            guard count < mostWaiting, !Task.isCancelled else { return false }
            count += 1
            return true
        }
        guard mayAsk else { return nil }
        let (answers, answer) = AsyncStream.makeStream(of: T?.self)
        Thread.detachNewThread {
            let result = question()
            waiting.withLock { $0 -= 1 }
            answer.yield(result)
        }
        let timer = limit.map { limit in
            Task.detached { try? await Task.sleep(for: limit); answer.yield(nil) }
        }
        defer { timer?.cancel() }
        return await answers.first { _ in true } ?? nil
    }
}

/// A folder that a shell was in, as the shell reported it or the system saw it.
struct TerminalFolder: Equatable, Sendable {
    private struct File: Equatable { let device: UInt32, inode: UInt64 }
    let path: String
    /// Which folder it was, because another one can take its name. A report
    /// does not say.
    private let file: File?

    init(reported path: String) {
        (self.path, file) = (path, nil)
    }

    /// Where a running local process is. macOS sets up its own shells to report
    /// their folder only in Apple's Terminal.
    init?(of pid: pid_t) {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        file = File(device: info.pvi_cdir.vip_vi.vi_stat.vst_dev, inode: info.pvi_cdir.vip_vi.vi_stat.vst_ino)
    }

    /// For the title bar, which cuts off the end of a long path. That is the part
    /// that matters. Of a very long path the system leaves out the start, but what
    /// it gives is still longer than this.
    var name: String {
        let home = NSHomeDirectory()
        let name = (path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path).unicodeScalars
        return name.count > Self.longestName ? "…" + String(name.suffix(Self.longestName)) : String(name)
    }
    static let longestName = 60

    /// The path, if a shell can start there and it still leads to this folder:
    /// the end of a very long path could be another one. A shell that could not
    /// enter would quietly start in Drum's own folder. Asks the file system.
    var usablePath: String? {
        var status = stat()
        guard access(path, X_OK) == 0, stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { return nil }
        let found = File(device: UInt32(bitPattern: status.st_dev), inode: status.st_ino)
        return file == nil || file == found ? path : nil
    }
}
