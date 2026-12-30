import AppKit
import SwiftTerm

/// Font and colours for the tube. Monochrome uses phosphor brightness steps;
/// colour mode retains the ANSI hues. Equatable to apply only changed parts.
struct TerminalTheme: Equatable {
    let font: NSFont
    let phosphor: Phosphor
    let colourMode: TerminalColourMode
    let crtEnabled: Bool

    init(font: NSFont, phosphor: Phosphor, colourMode: TerminalColourMode = .monochrome, crtEnabled: Bool = true) {
        self.font = font
        self.phosphor = phosphor
        self.colourMode = colourMode
        self.crtEnabled = crtEnabled
    }

    @MainActor
    init(state: AppState) {
        self.init(font: Self.font(for: state.font, size: state.fontSize),
                  phosphor: state.crt.phosphor, colourMode: state.crt.colourMode, crtEnabled: state.crt.enabled)
    }

    static func font(for choice: TerminalFontChoice, size: Double) -> NSFont {
        guard let name = choice.postScriptName, let font = NSFont(name: name, size: size) else {
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        var attributes: [NSFontDescriptor.AttributeName: Any] = [:]
        if choice == .glassTTY { attributes[.characterSet] = font.coveredCharacterSet.subtracting(vt220Differs) }
        // macOS takes most symbols from Menlo, which is wider: ● would cover a part
        // of the next letter.
        if let menlo = NSFont(name: "Menlo-Regular", size: size) {
            let scale = AffineTransform(scale: font.maximumAdvancement.width / menlo.maximumAdvancement.width)
            attributes[.cascadeList] = [menlo.fontDescriptor.withMatrix(scale)]
        }
        return NSFont(descriptor: font.fontDescriptor.addingAttributes(attributes), size: size) ?? font
    }

    /// The VT220 had other characters in these places, or none, and so does its
    /// font: Œ for ×, and a small "A0" for a no-break space. Without them, macOS
    /// takes the right ones from another font.
    private static let vt220Differs = CharacterSet(charactersIn: "\u{A0}¤¦¨¬®¯´¸¾Ð×ÝÞð÷ýþÿ")

    /// Brightness for the 16 ANSI slots. Coloured output (prompts, Claude
    /// Code's UI) is most of what is on screen, so the floor is high: hues
    /// stay readable, black stays visible on a black tube, bright steps up.
    static let ansiBrightness: [Double] = [
        0.42, 0.82, 0.88, 0.94, 0.78, 0.84, 0.90, 0.96,   // normal 0–7
        0.52, 0.92, 0.96, 1.00, 0.88, 0.94, 0.98, 1.00,   // bright 8–15
    ]

    var foreground: NSColor { phosphor.nsColor }
    var background: NSColor { .black }

    /// The 16 ANSI colours as SwiftTerm colours (16-bit components).
    /// Components are clamped before the integer conversion: `UInt16(_:)`
    /// traps on anything outside `0...65535`, and a custom phosphor can carry
    /// extended-range values.
    var palette: [SwiftTerm.Color] {
        if colourMode == .preserveColours {
            // SwiftTerm's public palette contains mutable reference colours.
            // Copy them so this view never aliases process-wide defaults.
            return SwiftTerm.Color.xtermColors.map {
                SwiftTerm.Color(red: $0.red, green: $0.green, blue: $0.blue)
            }
        }
        let p = phosphor.clamped
        func channel(_ value: Float, _ b: Double) -> UInt16 {
            UInt16(min(max(Double(value) * b, 0), 1) * 65535)
        }
        return Self.ansiBrightness.map { b in
            SwiftTerm.Color(red: channel(p.red, b), green: channel(p.green, b), blue: channel(p.blue, b))
        }
    }

    /// Rebuild font metrics without SwiftTerm's font-resize soft reset. Font
    /// geometry changes still clear selection. Colour-only changes retain it.
    @MainActor
    func apply(to view: SwiftTerm.TerminalView, previous: TerminalTheme?) {
        if previous?.font != font {
            view.setAppearanceFont(font)
        }
        if previous?.phosphor != phosphor {
            view.nativeForegroundColor = foreground
            view.nativeBackgroundColor = background
            view.caretColor = foreground
            view.caretTextColor = .black
            view.selectedTextBackgroundColor = phosphor.nsColor(brightness: 0.45)
        }
        if previous?.crtEnabled != crtEnabled {
            // The tube's gain and bloom lift the background well clear of black
            // text. Drawn directly, only white is readable on every phosphor.
            view.selectedTextForegroundColor = crtEnabled ? .black : .white
        }
        if previous?.phosphor != phosphor || previous?.colourMode != colourMode {
            view.installColors(palette)
        }
    }
}

extension TerminalSession {
    /// Programs that change the text or the background colour ask for the old
    /// one when they are done (OSC 110 and 111), which SwiftTerm does not know.
    /// It derives most of the palette from these two, so whenever one is set, as
    /// with OSC 10 and 11, the palette starts afresh.
    func installColourResets() {
        for code in [110, 111] {
            view.getTerminal().registerOscHandler(code: code) { [weak self] _ in
                guard let self, let theme = appliedTheme else { return }
                if code == 110, view.nativeForegroundColor != theme.foreground { view.nativeForegroundColor = theme.foreground }
                if code == 111, view.nativeBackgroundColor != theme.background { view.nativeBackgroundColor = theme.background }
            }
        }
    }
}
