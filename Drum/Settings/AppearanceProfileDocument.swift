import SwiftUI
import UniformTypeIdentifiers

struct AppearanceProfileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    /// Suggested when exporting: the profile's name without what a file name
    /// cannot hold, a dot that would hide it, or more than fits next to ".json".
    private(set) var fileName = "Drum Appearance"

    init(profile: AppearanceProfile) throws {
        data = try AppearanceProfileEnvelope(profile: profile).encoded()
        let scalars = profile.name.unicodeScalars.map { $0 == "/" || $0 == ":" ? "-" : $0 }.drop { $0 == "." }
        var name = String(String.UnicodeScalarView(scalars))
        while name.utf8.count > 250 { name.removeLast() }
        if !name.isEmpty { fileName = name }
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw ProfileError.invalidAppearance }
        _ = try AppearanceProfileEnvelope.decode(data)
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    /// Read no more than the bound plus one byte, even for a huge selected file.
    static func read(from url: URL) throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw ProfileError.invalidAppearance }
        if let size = values.fileSize, size > AppearanceProfile.maximumFileBytes { throw ProfileError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: AppearanceProfile.maximumFileBytes + 1) ?? Data()
        guard data.count <= AppearanceProfile.maximumFileBytes else { throw ProfileError.tooLarge }
        return data
    }
}
