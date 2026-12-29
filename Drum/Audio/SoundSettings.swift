import Foundation

enum TerminalSound: String, CaseIterable, Codable, Sendable, Identifiable {
    case boot, bell, keyClick, flyback, hum
    var id: Self { self }
    var title: String {
        switch self {
        case .boot: "Boot tone"
        case .bell: "Terminal bell (BEL)"
        case .keyClick: "Key clicks"
        case .flyback: "CRT flyback whine"
        case .hum: "System hum"
        }
    }
    var isAmbient: Bool { self == .flyback || self == .hum }
}

struct SoundOption: Codable, Equatable, Sendable {
    var enabled = false
    var volume: Double = 0.3
}

/// Separate from CRT visuals: turning the shader off does not mute the terminal.
struct SoundSettings: Codable, Equatable, Sendable {
    var boot = SoundOption()
    var bell = SoundOption()
    var keyClick = SoundOption(volume: 0.25)
    var flyback = SoundOption(volume: 0.1)
    var hum = SoundOption(volume: 0.2)
    var mains: Mains = .hz60
    var flybackPitch: FlybackPitch = .hz15734

    enum Mains: Int, Codable, CaseIterable { case hz50 = 50, hz60 = 60 }
    enum FlybackPitch: Int, Codable, CaseIterable { case hz15625 = 15625, hz15734 = 15734 }

    subscript(sound: TerminalSound) -> SoundOption {
        get {
            switch sound {
            case .boot: boot
            case .bell: bell
            case .keyClick: keyClick
            case .flyback: flyback
            case .hum: hum
            }
        }
        set {
            switch sound {
            case .boot: boot = newValue
            case .bell: bell = newValue
            case .keyClick: keyClick = newValue
            case .flyback: flyback = newValue
            case .hum: hum = newValue
            }
        }
    }

    func gain(for sound: TerminalSound) -> Float {
        let volume = self[sound].volume
        return Float(volume.isFinite ? min(1, max(0, volume)) : 0)
    }

    private enum CodingKeys: CodingKey { case boot, bell, keyClick, flyback, hum, mains, flybackPitch }
    private enum OptionKeys: CodingKey { case enabled, volume }
    init() {}
    /// Each field falls back alone, so a damaged or unknown value, or a field
    /// added later, never resets the other sounds.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func option(_ key: CodingKeys, _ fallback: SoundOption) -> SoundOption {
            guard let o = try? c.nestedContainer(keyedBy: OptionKeys.self, forKey: key) else { return fallback }
            let volume = (try? o.decode(Double.self, forKey: .volume)) ?? fallback.volume
            return SoundOption(enabled: (try? o.decode(Bool.self, forKey: .enabled)) ?? fallback.enabled,
                               volume: volume.isFinite ? min(1, max(0, volume)) : 0)
        }
        boot = option(.boot, boot)
        bell = option(.bell, bell)
        keyClick = option(.keyClick, keyClick)
        flyback = option(.flyback, flyback)
        hum = option(.hum, hum)
        mains = (try? c.decode(Mains.self, forKey: .mains)) ?? mains
        flybackPitch = (try? c.decode(FlybackPitch.self, forKey: .flybackPitch)) ?? flybackPitch
    }
}
