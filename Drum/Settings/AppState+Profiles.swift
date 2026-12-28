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

    var canRestoreAppearance: Bool { unsavedAppearance != nil && unsavedAppearance != currentAppearance }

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

    @discardableResult
    func saveAppearance(named name: String) throws -> AppearanceProfile {
        try addUserProfile(.init(id: UUID().uuidString, name: try ProfileValidation.name(name), appearance: currentAppearance))
    }

    @discardableResult
    func importAppearance(_ data: Data) throws -> AppearanceProfile {
        try addUserProfile(AppearanceProfileEnvelope.decode(data))
    }
}
