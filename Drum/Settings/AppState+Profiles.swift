import Foundation

extension AppState {
    var appearanceProfiles: [AppearanceProfile] { AppearanceProfile.factory + userProfiles }

    var currentAppearance: AppearanceConfiguration {
        let p = crt.phosphor
        let matches = preset.phosphor.map { $0.red == p.red && $0.green == p.green && $0.blue == p.blue } ?? true
        return .init(crt: crt, preset: matches ? preset : .custom, font: font, fontSize: fontSize)
    }

    func apply(_ profile: AppearanceProfile) { replaceAppearance(with: profile.appearance) }

    /// Phosphor, colour mode and font are not part of the tube.
    func resetTube() {
        var appearance = currentAppearance
        appearance.crt = CRTSettings()
        appearance.crt.phosphor = crt.phosphor
        appearance.crt.colourMode = crt.colourMode
        replaceAppearance(with: appearance)
    }

    func canUpdateProfile(id: String) -> Bool {
        userProfiles.contains { $0.id == id && $0.appearance != currentAppearance }
    }

    /// Not once it has been saved: then it is in the list.
    var canRestoreAppearance: Bool {
        guard let unsavedAppearance, unsavedAppearance != currentAppearance else { return false }
        return !appearanceProfiles.contains { $0.appearance == unsavedAppearance }
    }

    func restoreAppearance() {
        if let unsavedAppearance { replaceAppearance(with: unsavedAppearance) }
    }

    private func replaceAppearance(with appearance: AppearanceConfiguration) {
        let current = currentAppearance
        guard current != appearance else { return }
        if !appearanceProfiles.contains(where: { $0.appearance == current }) { unsavedAppearance = current }
        crt = appearance.crt
        preset = appearance.preset
        font = appearance.font
        fontSize = appearance.fontSize
    }

    /// "Tube", "Tube 2" and so on. The list shows nothing but the name.
    func distinctName(_ name: String) -> String {
        func key(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: nil) }
        let taken = Set(appearanceProfiles.map { key($0.name) })
        var (distinct, number) = (name, 1)
        while taken.contains(key(distinct)) {
            number += 1
            let room = ProfileValidation.maximumNameLength - "\(number)".count - 1
            distinct = name.prefix(room).trimmingCharacters(in: .whitespaces) + " \(number)"
        }
        return distinct
    }

    @discardableResult
    func saveAppearance(named name: String) throws -> AppearanceProfile {
        try addUserProfile(.init(id: UUID().uuidString, name: try ProfileValidation.name(name), appearance: currentAppearance))
    }

    @discardableResult
    func importAppearance(_ data: Data) throws -> AppearanceProfile {
        try addUserProfile(AppearanceProfileEnvelope.decode(data))
    }
}
