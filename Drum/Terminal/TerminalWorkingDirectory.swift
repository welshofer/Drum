import Foundation

/// OSC 7 is untrusted process output. Remote locations cannot select a local
/// launch directory; stale reports are checked again immediately before launch.
enum TerminalWorkingDirectory {
    static func localPath(_ report: String?) -> String? {
        guard let report, let url = URL(string: report), url.isFileURL,
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, url.path.hasPrefix("/") else { return nil }
        let host = url.host?.lowercased() ?? ""
        let localHosts = ["", "localhost", shellHostName, ProcessInfo.processInfo.hostName.lowercased()]
        guard localHosts.contains(host), isDirectory(url.path) else { return nil }
        return url.standardizedFileURL.path
    }

    /// The name shells put in their reports. Foundation's can be a different,
    /// Bonjour name, and then every local report would look remote.
    private static var shellHostName: String {
        var name = [UInt8](repeating: 0, count: Int(MAXHOSTNAMELEN))
        let result = name.withUnsafeMutableBytes { gethostname($0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count) }
        return result == 0 ? String(decoding: name.prefix { $0 != 0 }, as: UTF8.self).lowercased() : ""
    }

    static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }
}
