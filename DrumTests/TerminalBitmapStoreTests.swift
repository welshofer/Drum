import AppKit
import Testing
@testable import Drum

@Suite(.serialized) @MainActor
struct TerminalBitmapStoreTests {
    @Test(arguments: [CGFloat(1), CGFloat(2)])
    func partialRedrawsMatchFullCapturesAndPreservePublishedImages(scale: CGFloat) throws {
        let view = PatternView(scale: scale)
        let store = TerminalBitmapStore()
        let original = try #require(store.capture(view, scale: scale, liveResize: false))
        let originalPixels = pixels(original)
        _ = store.capture(view, scale: scale, liveResize: false)

        // These changes land in alternating buffers. Each must include damage
        // from the intervening frame as well as the current frame.
        for row in [0, 1, 2, 1, 2, 3] {
            view.rows[row] = view.rows[row] == .red ? .blue : .red
            let rect = CGRect(x: 0, y: CGFloat(row) * 10, width: view.bounds.width, height: 10)
            store.invalidate(rect)
            let image = try #require(store.capture(view, scale: scale, liveResize: false))
            #expect(pixels(image) == pixels(try reference(view)))
            #expect(pixels(original) == originalPixels)
            #expect(store.lastDrawnRect.height < view.bounds.height)
        }
        #expect(store.allocationCount == 2)
    }

    /// SwiftTerm puts views on top for text that is being composed and for the
    /// address of a link.
    @Test(arguments: [true, false]) func linesKeepTheirTextBesideOtherText(isComposed: Bool) throws {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
        view.feed(text: "first line\u{1B}[8Hsecond")
        if isComposed {
            view.setMarkedText("かな", selectedRange: NSRange(location: 0, length: 2), replacementRange: NSRange(location: NSNotFound, length: 0))
        } else {
            let label = NSTextField(string: "https://example.com")
            label.frame = CGRect(x: 0, y: 0, width: 140, height: 14)
            view.addSubview(label)
        }
        let onTop = try #require(view.subviews.last).frame, top = CGRect(x: 0, y: 208, width: 480, height: 32)
        #expect(!onTop.isEmpty && !onTop.intersects(top))
        let store = TerminalBitmapStore()
        _ = store.capture(view, scale: 2, liveResize: false)
        let all = try #require(store.capture(view, scale: 2, liveResize: false))
        store.invalidate(onTop)
        store.invalidate(top)
        let parts = try #require(store.capture(view, scale: 2, liveResize: false))
        #expect(store.lastDrawnRects.count == 2 && pixels(parts) == pixels(all))
    }

    @Test(arguments: [CGFloat(1), CGFloat(2)])
    func liveResizeReusesCapacityAndCropsWithoutStretching(scale: CGFloat) throws {
        let view = PatternView(scale: scale)
        let store = TerminalBitmapStore()
        for width in 41...80 {
            view.setFrameSize(CGSize(width: width, height: 40 + width % 9))
            let image = try #require(store.capture(view, scale: scale, liveResize: true))
            #expect(image.width == width * Int(scale))
            #expect(image.height == Int(view.bounds.height * scale))
            #expect(pixels(image) == pixels(try reference(view)))
        }
        #expect(store.allocationCount == 2)
        let settled = try #require(store.capture(view, scale: scale, liveResize: false))
        #expect(pixels(settled) == pixels(try reference(view)))
        #expect(store.allocationCount == 4)
    }

    @Test func scaleAndFullInvalidationsReplaceEveryPixel() throws {
        let view = PatternView(scale: 1)
        let store = TerminalBitmapStore()
        _ = store.capture(view, scale: 1, liveResize: false)
        _ = store.capture(view, scale: 1, liveResize: false)
        view.testScale = 2
        let image = try #require(store.capture(view, scale: 2, liveResize: false))
        #expect(image.width == 80 && image.height == 80)
        #expect(pixels(image) == pixels(try reference(view)))
        for (color, everything) in [(NSColor.green, nil), (.blue, CGRect.infinite)] {
            view.rows = [color, color, color, color]
            store.invalidate(everything)
            for _ in 0..<2 {
                let refreshed = try #require(store.capture(view, scale: 2, liveResize: false))
                #expect(pixels(refreshed) == pixels(try reference(view)))
            }
        }
    }

    @Test func erasingTextClearsOldPixelsAndOutsideDamageIsHarmless() throws {
        let view = PatternView(scale: 2)
        let store = TerminalBitmapStore()
        _ = store.capture(view, scale: 2, liveResize: false)
        _ = store.capture(view, scale: 2, liveResize: false)
        view.rows[1] = .clear
        store.invalidate(CGRect(x: 0, y: 10, width: 40, height: 10))
        _ = store.capture(view, scale: 2, liveResize: false)
        let image = try #require(store.capture(view, scale: 2, liveResize: false))
        #expect(pixels(image) == pixels(try reference(view)))
        store.invalidate(CGRect(x: 100, y: 100, width: 10, height: 10))
        let unchanged = try #require(store.capture(view, scale: 2, liveResize: false))
        #expect(pixels(unchanged) == pixels(image))
    }

    @Test(arguments: [CGFloat(1), CGFloat(2)])
    func distantRowsAndScrollbarKeepIndependentDamage(scale: CGFloat) throws {
        let view = PatternView(scale: scale)
        let store = TerminalBitmapStore()
        _ = store.capture(view, scale: scale, liveResize: false)
        _ = store.capture(view, scale: scale, liveResize: false)
        view.rows[0] = .blue
        view.rows[3] = .red
        store.invalidate(CGRect(x: 0, y: 0, width: 40, height: 10))
        store.invalidate(CGRect(x: 0, y: 30, width: 40, height: 10))
        for _ in 0..<2 {
            let image = try #require(store.capture(view, scale: scale, liveResize: false))
            #expect(pixels(image) == pixels(try reference(view)))
            #expect(store.lastDrawnRects.count == 2)
            #expect(store.lastDrawnArea == 800, "Untouched middle rows must not be redrawn")
        }
        view.rows[1] = .clear
        view.stripe = .magenta
        store.invalidate(CGRect(x: 0, y: 10, width: 40, height: 10))
        store.invalidate(CGRect(x: 3, y: 0, width: 2, height: 40))
        for _ in 0..<2 {
            let image = try #require(store.capture(view, scale: scale, liveResize: false))
            #expect(pixels(image) == pixels(try reference(view)))
            #expect(store.lastDrawnRects.count == 2)
            #expect(store.lastDrawnArea == 480, "A scrollbar crossing a row must not dirty the full view")
        }
    }

    @Test func fragmentedAndDenseDamageFallBackToFullRedraw() throws {
        let view = PatternView(scale: 1)
        let store = TerminalBitmapStore()
        _ = store.capture(view, scale: 1, liveResize: false)
        _ = store.capture(view, scale: 1, liveResize: false)
        for y in 0..<4 {
            for x in 0..<5 {
                store.invalidate(CGRect(x: x * 8, y: y * 10, width: 1, height: 1))
            }
        }
        _ = store.capture(view, scale: 1, liveResize: false)
        #expect(store.lastDrawnRects == [view.bounds])
        _ = store.capture(view, scale: 1, liveResize: false)
        store.invalidate(CGRect(x: 0, y: 0, width: 40, height: 30))
        _ = store.capture(view, scale: 1, liveResize: false)
        #expect(store.lastDrawnRects == [view.bounds])
    }

    @Test func sRGBCapturePreservesColoredAndTranslucentContent() throws {
        let view = PatternView(scale: 2)
        view.rows = [NSColor(srgbRed: 0.19, green: 0.68, blue: 0.43, alpha: 0.6),
                     NSColor(srgbRed: 1, green: 0.69, blue: 0.16, alpha: 1),
                     NSColor(displayP3Red: 0.35, green: 0.65, blue: 0.44, alpha: 0.6),
                     NSColor(srgbRed: 0.8, green: 0.7, blue: 0.6, alpha: 0.25)]
        let store = TerminalBitmapStore()
        let image = try #require(store.capture(view, scale: 2, liveResize: false))
        #expect(image.colorSpace?.name == CGColorSpace.sRGB)
        #expect(CapturePixels.matches(image, try reference(view), tolerance: 1))
    }

    private func reference(_ view: NSView) throws -> CGImage {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.cgImage)
    }

    private func pixels(_ image: CGImage) -> [UInt8] {
        CapturePixels.rgba(image)
    }
}

@MainActor
private final class PatternView: NSView {
    var rows: [NSColor] = [.red, .green, .blue, .white]
    var stripe: NSColor = .yellow
    var testScale: CGFloat

    init(scale: CGFloat) {
        testScale = scale
        super.init(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func bitmapImageRepForCachingDisplay(in rect: NSRect) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                  pixelsWide: Int(ceil(rect.width * testScale)),
                                  pixelsHigh: Int(ceil(rect.height * testScale)),
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 32)
        rep?.size = rect.size
        return rep
    }

    override func draw(_ dirtyRect: NSRect) {
        for (row, color) in rows.enumerated() {
            color.setFill()
            CGRect(x: 0, y: CGFloat(row) * 10, width: bounds.width, height: 10).fill()
        }
        // A narrow stripe exposes accidental scaling and horizontal offsets.
        stripe.setFill()
        CGRect(x: 3, y: 0, width: 2, height: bounds.height).fill()
    }
}
