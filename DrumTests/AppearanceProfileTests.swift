import Foundation
import Testing
@testable import Drum

@Suite(.serialized) @MainActor
struct AppearanceProfileTests {
    @Test func savedAppearanceRoundTripsAndAppliesWithoutChangingSound() throws {
        let suite = "drum.profiles.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        defer { state.terminal.shutdown() }
        state.preset = .custom
        state.crt.phosphor.red = 0.13
        state.crt.phosphor.bloomRadius = 6.5
        state.crt.barrelX = 0.13
        state.crt.animated = false
        state.crt.enabled = false
        state.crt.colourMode = .preserveColours
        state.font = .ibmVGA
        state.fontSize = 27
        let appearance = state.currentAppearance
        let profile = try state.saveAppearance(named: "  My Tube  ")
        #expect(profile.name == "My Tube")
        let data = try AppearanceProfileEnvelope(profile: profile).encoded()
        let envelope = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let encodedAppearance = envelope["appearance"] as! [String: Any]
        let encodedCRT = encodedAppearance["crt"] as! [String: Any]
        #expect(encodedCRT["scale"] == nil)
        let imported = try state.importAppearance(data)
        #expect(imported.id != profile.id)
        #expect(imported.appearance == appearance)
        let restored = AppState(defaults: defaults)
        defer { restored.terminal.shutdown() }
        #expect(restored.userProfiles == state.userProfiles)
        let sound = state.sound
        let view = state.terminal.view
        let terminal = view.getTerminal()
        state.apply(AppearanceProfile.factory[0])
        state.apply(imported)
        #expect(state.currentAppearance == appearance)
        #expect(state.sound == sound)
        #expect(state.terminal.view === view && view.getTerminal() === terminal)
    }

    @Test func anUnsavedLookSurvivesTryingProfilesAndResettingTheTube() throws {
        let suite = "drum.profiles.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        defer { state.terminal.shutdown() }
        state.apply(AppearanceProfile.factory[1])
        state.apply(AppearanceProfile.factory[2])
        state.select(.ibmVGA)
        state.fontSize = 27
        state.customColor = .init(red: 0.2, green: 0.6, blue: 0.9)
        state.crt.vignette = 0.9
        let tuned = state.currentAppearance
        #expect(!state.canRestoreAppearance)
        for profile in AppearanceProfile.factory {
            state.apply(profile)
            #expect(state.currentAppearance == profile.appearance && state.canRestoreAppearance)
        }
        state.restoreAppearance()
        #expect(state.currentAppearance == tuned && !state.canRestoreAppearance, "However many profiles were tried")
        state.resetTube()
        let reset = state.currentAppearance
        #expect(state.crt.vignette == CRTSettings().vignette && state.crt.phosphor == tuned.crt.phosphor && state.font == .ibmVGA)
        state.restoreAppearance()
        #expect(state.currentAppearance == tuned)
        state.restoreAppearance()
        #expect(state.currentAppearance == reset, "Two unsaved looks take turns")
        state.restoreAppearance()
        // A saved look is in the list, so it does not push out an unsaved one.
        let saved = try state.saveAppearance(named: "Tuned")
        state.apply(AppearanceProfile.factory[0])
        state.restoreAppearance()
        #expect(state.currentAppearance == reset && saved.appearance == tuned)
        let last = try state.saveAppearance(named: "Reset")
        state.apply(AppearanceProfile.factory[0])
        #expect(!state.canRestoreAppearance, "Nothing is unsaved any more")
        state.removeAppearance(id: last.id)
        #expect(state.canRestoreAppearance)
    }

    @Test func aSavedProfileCanTakeOverTheCurrentLook() throws {
        let suite = "drum.profiles.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        defer { state.terminal.shutdown() }
        state.crt.vignette = 0.9
        let first = try state.saveAppearance(named: "First")
        let second = try state.saveAppearance(named: "Second")
        state.crt.vignette = 0.4
        #expect(state.canUpdateProfile(id: first.id) && !state.canUpdateProfile(id: "factory.amber") && !state.canUpdateProfile(id: "gone"))
        state.updateProfile(id: first.id)
        let look = state.currentAppearance
        #expect(state.userProfiles == [AppearanceProfile(id: first.id, name: "First", appearance: look), second])
        #expect(!state.canUpdateProfile(id: first.id), "Nothing is left to save")
        // An unsaved look that is waiting to be restored keeps waiting.
        state.crt.vignette = 0.6
        let waiting = state.currentAppearance
        state.apply(second)
        state.crt.vignette = 0.4
        state.updateProfile(id: second.id)
        state.restoreAppearance()
        #expect(state.currentAppearance == waiting)
        let relaunched = AppState(defaults: defaults)
        defer { relaunched.terminal.shutdown() }
        #expect(relaunched.userProfiles.map(\.appearance) == [look, look])
        state.updateProfile(id: "factory.amber")
        #expect(AppearanceProfile.factory[0].appearance != state.currentAppearance)
    }

    @Test func profilesWithTheSameNameCanBeToldApart() throws {
        let suite = "drum.profiles.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        defer { state.terminal.shutdown() }
        let tube = try state.saveAppearance(named: "Tube")
        #expect(tube.name == "Tube")
        #expect(try state.saveAppearance(named: " tube ").name == "tube 2", "Case alone is no difference")
        #expect(try state.importAppearance(AppearanceProfileEnvelope(profile: tube).encoded()).name == "Tube 3")
        #expect(try state.saveAppearance(named: "Vintage Amber").name == "Vintage Amber 2", "Nor from a factory profile")
        let longest = String(repeating: "é", count: 64)
        #expect(try state.saveAppearance(named: longest).name == longest)
        #expect(try state.saveAppearance(named: longest).name == String(repeating: "é", count: 62) + " 2")
        let words = String(repeating: "x", count: 61) + " AB"
        _ = try state.saveAppearance(named: words)
        #expect(try state.saveAppearance(named: words).name == String(repeating: "x", count: 61) + " 2")
        _ = try state.saveAppearance(named: "Weiß")
        #expect(try state.saveAppearance(named: "WEISS").name == "WEISS 2")
        #expect(try state.saveAppearance(named: "WEIẞ").name == "WEIẞ 3")
        let relaunched = AppState(defaults: defaults)
        defer { relaunched.terminal.shutdown() }
        #expect(relaunched.userProfiles == state.userProfiles)
    }

    @Test func importRejectsInvalidDocumentsWithoutPartialMutation() throws {
        let suite = "drum.profiles.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        defer { state.terminal.shutdown() }
        let original = state.currentAppearance
        let data = try AppearanceProfileEnvelope(profile: AppearanceProfile.factory[0]).encoded()
        let malformed: [Data] = [
            Data("{}".utf8), Data(repeating: 32, count: AppearanceProfile.maximumFileBytes + 1),
            try changed(data) { $0["version"] = 99 },
            try changed(data) { $0["name"] = "bad\nname" },
            try changedAppearance(data) { $0["fontSize"] = 100 },
            try changedCRT(data) { $0["brightness"] = "bright" },
            try changedCRT(data) { $0["barrelX"] = 0.151 },
            try changedCRT(data) { $0["enabled"] = 1 },
            try changedCRT(data) { $0["scanlines"] = nil },
            try changedCRT(data) { $0["colourMode"] = "unknown" },
            try changedCRT(data) {
                var p = $0["phosphor"] as! [String: Any]
                p["red"] = "red"
                $0["phosphor"] = p
            }
        ]
        for invalid in malformed {
            #expect(throws: ProfileError.self) { try state.importAppearance(invalid) }
            #expect(state.userProfiles.isEmpty)
            #expect(state.currentAppearance == original)
        }
    }

    @Test func unknownFontFallsBackAndRuntimeScaleIsExcluded() throws {
        let data = try AppearanceProfileEnvelope(profile: AppearanceProfile.factory[0]).encoded()
        let changed = try changedAppearance(data) { $0["font"] = "a-font-this-machine-does-not-have" }
        let imported = try AppearanceProfileEnvelope.decode(changed)
        #expect(imported.appearance.font == .system)
        #expect(imported.appearance.fontSize == 20)
        var crt = CRTSettings()
        crt.scale = 3
        let configuration = AppearanceConfiguration(crt: crt, preset: .amber, font: .system, fontSize: 14)
        #expect(configuration.crt.scale == 1)
    }

    @Test func everySliderUpperBoundCanBeShared() throws {
        var crt = CRTSettings()
        crt.barrelX = 0.15; crt.barrelY = 0.15; crt.wobble = 0.01
        crt.scanlines = 0.5; crt.grille = 0.3; crt.vignette = 1.5
        crt.brightness = 2; crt.bezelCornerRadius = 120
        crt.phosphor.bloomRadius = 8; crt.phosphor.bloomStrength = 2
        let profile = AppearanceProfile(id: "test", name: "Bounds", appearance: .init(
            crt: crt, preset: .amber, font: .system, fontSize: 48))
        let data = try AppearanceProfileEnvelope(profile: profile).encoded()
        #expect(try AppearanceProfileEnvelope.decode(data).appearance == profile.appearance)
    }

    @Test func userProfileLimitAndFactoryProtection() throws {
        let suite = "drum.profiles.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        defer { state.terminal.shutdown() }
        for index in 0..<AppearanceProfile.maximumCount { try state.saveAppearance(named: "Profile \(index)") }
        #expect(throws: ProfileError.self) { try state.saveAppearance(named: "One too many") }
        state.removeAppearance(id: "factory.amber")
        #expect(state.appearanceProfiles.count == AppearanceProfile.maximumCount + AppearanceProfile.factory.count)
        state.removeAppearance(id: state.userProfiles[0].id)
        try state.saveAppearance(named: "Replacement")
        #expect(state.userProfiles.count == AppearanceProfile.maximumCount)
        #expect(throws: ProfileError.self) { try state.saveAppearance(named: String(repeating: "a", count: 65)) }
    }

    @Test func unreadableSavedProfileKeepsTheOthersThroughTheNextSave() throws {
        let suite = "drum.profiles.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "drum.profiles.v1"
        let original = AppState(defaults: defaults)
        defer { original.terminal.shutdown() }
        for name in ["First", "From a newer build", "Last"] { try original.saveAppearance(named: name) }
        var records = try JSONSerialization.jsonObject(with: #require(defaults.data(forKey: key))) as! [[String: Any]]
        var appearance = records[1]["appearance"] as! [String: Any]
        var crt = appearance["crt"] as! [String: Any]
        crt["colourMode"] = "futureMode"
        appearance["crt"] = crt
        records[1]["appearance"] = appearance
        let stored = try JSONSerialization.data(withJSONObject: records)
        defaults.set(stored, forKey: key)

        let state = AppState(defaults: defaults)
        defer { state.terminal.shutdown() }
        #expect(state.userProfiles == [original.userProfiles[0], original.userProfiles[2]])
        try state.saveAppearance(named: "Added")
        let restored = AppState(defaults: defaults)
        defer { restored.terminal.shutdown() }
        #expect(restored.userProfiles.map(\.name) == ["First", "Last", "Added"])
        #expect(defaults.data(forKey: "drum.profiles.v1.recovery") == stored,
                "Saving again must not destroy the record this build could not read")

        // A list that cannot be read at all is kept too.
        let damaged = Data("not JSON".utf8)
        defaults.set(damaged, forKey: key)
        let empty = AppState(defaults: defaults)
        defer { empty.terminal.shutdown() }
        #expect(empty.userProfiles.isEmpty)
        #expect(defaults.data(forKey: "drum.profiles.v1.recovery") == damaged)
    }

    @Test func exportSuggestsTheProfileNameAsASafeVisibleFileName() throws {
        let appearance = AppearanceProfile.factory[0].appearance
        for (name, file) in [("Vintage Amber", "Vintage Amber"), ("Night/Shift: 2", "Night-Shift- 2"), (".hidden", "hidden"),
                             ("...", "Drum Appearance"), ("界 café", "界 café"), (".\u{301}Amber", "\u{301}Amber"), ("a/\u{301}b", "a-\u{301}b"),
                             (String(repeating: "🎨", count: 64), String(repeating: "🎨", count: 62))] {
            let profile = AppearanceProfile(id: "test", name: name, appearance: appearance)
            let suggested = try AppearanceProfileDocument(profile: profile).fileName
            #expect(suggested == file && (suggested + ".json").utf8.count <= 255)
        }
    }

    @Test func selectedLargeFileIsRejectedByBoundedReader() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("drum-profile-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 200_000_000)
        try handle.close()
        #expect(throws: ProfileError.self) { try AppearanceProfileDocument.read(from: url) }
    }

    private func changed(_ data: Data, edit: (inout [String: Any]) -> Void) throws -> Data {
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func changedAppearance(_ data: Data, edit: (inout [String: Any]) -> Void) throws -> Data {
        try changed(data) {
            var appearance = $0["appearance"] as! [String: Any]
            edit(&appearance)
            $0["appearance"] = appearance
        }
    }

    private func changedCRT(_ data: Data, edit: (inout [String: Any]) -> Void) throws -> Data {
        try changedAppearance(data) {
            var crt = $0["crt"] as! [String: Any]
            edit(&crt)
            $0["crt"] = crt
        }
    }
}
