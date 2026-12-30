import Testing
import AppKit
@testable import Drum

struct TerminalThemeTests {
    @Test func paletteIsMonochromePhosphor() {
        let theme = TerminalTheme(font: .monospacedSystemFont(ofSize: 14, weight: .regular), phosphor: .p3Amber)
        let palette = theme.palette
        #expect(palette.count == 16)
        // Every entry is the amber hue at some brightness: channel ratios stay fixed.
        for c in palette where c.red > 0 {
            let ratio = Double(c.green) / Double(c.red)
            #expect(abs(ratio - 0.69) < 0.02)
        }
    }

    @Test func extendedRangePhosphorDoesNotTrap() {
        // ColorPicker → Color.resolve can return components outside 0...1.
        var p = Phosphor.p3Amber
        p.setColor(.init(red: 1.08, green: -0.02, blue: 0.5))
        #expect(p.red == 1 && p.green == 0 && p.blue == 0.5)
        var raw = Phosphor.p3Amber
        raw.red = 1.3
        raw.blue = -0.4
        let theme = TerminalTheme(font: .monospacedSystemFont(ofSize: 14, weight: .regular), phosphor: raw)
        #expect(theme.palette.count == 16)
        #expect(theme.palette.allSatisfy { $0.blue == 0 })
    }

    @Test @MainActor func selectedTextIsReadableWithoutTheTubeEffects() throws {
        let blue = Phosphor(red: 0, green: 0, blue: 1, bloomRadius: 0, bloomStrength: 0)
        let full = Phosphor(red: 1, green: 1, blue: 1, bloomRadius: 0, bloomStrength: 0)
        let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
        var previous: TerminalTheme?
        for phosphor in [Phosphor.p3Amber, .p1Green, .p4White, blue, full] {
            for crtEnabled in [true, false] {
                let theme = TerminalTheme(font: font, phosphor: phosphor, crtEnabled: crtEnabled)
                theme.apply(to: view, previous: previous)
                previous = theme
                let background = view.selectedTextBackgroundColor
                #expect(background == phosphor.nsColor(brightness: 0.45))
                if crtEnabled {
                    #expect(view.selectedTextForegroundColor == .black, "The mask and bloom depend on this look")
                } else {
                    let ratio = try contrast(view.selectedTextForegroundColor, background)
                    #expect(ratio >= 4.5, "\(phosphor) gives \(ratio):1")
                }
            }
        }
    }

    /// WCAG 2 contrast ratio.
    private func contrast(_ a: NSColor, _ b: NSColor) throws -> Double {
        func luminance(_ color: NSColor) throws -> Double {
            let c = try #require(color.usingColorSpace(.sRGB))
            func linear(_ v: CGFloat) -> Double { v <= 0.04045 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        }
        let (x, y) = (try luminance(a), try luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test func brightVariantsAreBrighter() {
        for i in 0..<8 {
            #expect(TerminalTheme.ansiBrightness[i + 8] > TerminalTheme.ansiBrightness[i])
        }
    }

    /// The VT220 showed × as Œ, and a no-break space as a small "A0".
    @Test func charactersThatTheVT220DidNotHaveAreRight() throws {
        let font = TerminalTheme.font(for: .glassTTY, size: 20)
        func isFromAnotherFont(_ character: Character) throws -> Bool {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(character), attributes: [.font: font]))
            let run = try #require((CTLineGetGlyphRuns(line) as? [CTRun])?.first)
            return ((CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as? NSFont)?.fontName != font.fontName
        }
        let latin = (0x21...0xFF).filter { !(0x7F...0x9F).contains($0) }.compactMap(Unicode.Scalar.init).map(Character.init)
        #expect(try String(latin.filter(isFromAnotherFont)) == "\u{A0}¤¦¨¬®¯´¸¾Ð×ÝÞð÷ýþÿ")
        #expect(try !isFromAnotherFont("ж"), "Russian is part of it")
    }

    @Test @MainActor func aNoBreakSpaceLooksLikeAnyOther() throws {
        let pictures = try ["10 000 km", "10\u{A0}000\u{A0}km"].map { text in
            let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
            TerminalTheme(font: TerminalTheme.font(for: .glassTTY, size: 20), phosphor: .p4White).apply(to: view, previous: nil)
            view.feed(text: "\u{1B}[?25l" + text)
            return CapturePixels.rgba(try #require(TerminalBitmapStore().capture(view, scale: 2, liveResize: false)))
        }
        #expect(pictures[0] == pictures[1])
    }

    /// They come from a wider font, and would cover a part of the next letter.
    @Test(arguments: [TerminalFontChoice.glassTTY, .ibmVGA], [8, 16, 20, 31]) @MainActor func symbolsStayInTheirCell(font: TerminalFontChoice, size: Double) throws {
        let symbols = "●★☐✔✗✻❯→≠≤×…—α"
        let pictures = try [symbols, String(repeating: " ", count: symbols.count)].map { text in
            let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 100))
            TerminalTheme(font: TerminalTheme.font(for: font, size: size), phosphor: .p4White).apply(to: view, previous: nil)
            view.feed(text: "\u{1B}[?25l" + text.map { "\($0)1" }.joined())
            let cell = view.caretFrame.width * 2
            let image = try #require(TerminalBitmapStore().capture(view, scale: 2, liveResize: false))
            return try (0..<symbols.count).map { index in
                try #require(image.cropping(to: CGRect(x: CGFloat(2 * index + 1) * cell, y: 0, width: cell, height: view.rowHeight * 2)))
            }
        }
        // Smoothing may leave a trace beyond the edge.
        let covered = zip(symbols, zip(pictures[0], pictures[1])).filter { !CapturePixels.matches($1.0, $1.1, tolerance: 100) }.map(\.0)
        #expect(covered.isEmpty, "\(String(covered))")
    }

    @Test func bundledFontsResolveOrFallBack() {
        // In the test host the bundled fonts are registered via ATSApplicationFontsPath;
        // either way the theme must always hand back a usable font.
        for choice in TerminalFontChoice.allCases {
            let font = TerminalTheme.font(for: choice, size: choice.defaultSize)
            let size = Double(font.pointSize)
            #expect(abs(size - choice.defaultSize) < 0.001)
            #expect(font.isFixedPitch)
        }
    }

    @Test @MainActor func customColourSwitchesPreset() {
        let suite = "drum.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.select(.green)
        #expect(state.preset == .green && state.crt.phosphor == .p1Green)
        state.customColor = .red
        #expect(state.preset == .custom)
        #expect(state.crt.phosphor.bloomRadius == Phosphor.p1Green.bloomRadius)
    }

    @Test @MainActor func savedGreenRecoversMissingOrInvalidCRT() {
        for data in [nil, Data("invalid JSON".utf8), Data(#"{"brightness":"invalid"}"#.utf8)] as [Data?] {
            let suite = "drum.tests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = SettingsStore(defaults: defaults)
            store.save(PhosphorPreset.green, for: .preset)
            if let data { defaults.set(data, forKey: "drum.crt.v3") }
            let state = AppState(defaults: defaults)
            #expect(state.preset == .green)
            #expect(state.crt.phosphor == .p1Green)
            let restored = AppState(defaults: defaults)
            #expect(restored.preset == .green)
            #expect(restored.crt.phosphor == .p1Green)
            let theme = TerminalTheme(font: .monospacedSystemFont(ofSize: 14, weight: .regular),
                                      phosphor: restored.crt.phosphor)
            #expect(theme.palette.allSatisfy { $0.green >= $0.red && $0.green >= $0.blue })
        }
    }

    @Test @MainActor func survivingPresetRepairsMismatchedTintWithoutResettingBloom() {
        let suite = "drum.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        var saved = CRTSettings()
        saved.phosphor.bloomRadius = 7
        saved.phosphor.bloomStrength = 0.1
        saved.brightness = 1.1
        store.save(saved, for: .crt)
        store.save(PhosphorPreset.green, for: .preset)
        let state = AppState(defaults: defaults)
        #expect(state.preset == .green)
        #expect(state.crt.phosphor.red == Phosphor.p1Green.red)
        #expect(state.crt.phosphor.green == Phosphor.p1Green.green)
        #expect(state.crt.phosphor.blue == Phosphor.p1Green.blue)
        #expect(state.crt.phosphor.bloomRadius == 7 && state.crt.phosphor.bloomStrength == 0.1)
        #expect(state.crt.brightness == 1.1)
    }
}
