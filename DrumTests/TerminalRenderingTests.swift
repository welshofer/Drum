import Accessibility
import AppKit
import QuartzCore
import SwiftUI
import SwiftTerm
import Testing
@testable import Drum

@Suite(.serialized) @MainActor
struct TerminalRenderingTests {
    @Test(arguments: [640, 1280, 2560])
    func curvedPointerDispatchMatchesNativeSelectionLinksAndMouseReports(stageWidth: Int) async throws {
        let size = CGSize(width: stageWidth, height: stageWidth == 2560 ? 720 : 400)
        let window = TestWindow(contentRect: CGRect(origin: CGPoint(x: 100, y: 100), size: size),
                                styleMask: .titled, backing: .buffered, defer: false)
        let view = DrumTerminalView(frame: CGRect(x: 28, y: 18, width: size.width - 56, height: size.height - 40))
        let content = NSView(frame: CGRect(origin: .zero, size: size))
        content.addSubview(view)
        window.contentView = content
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        defer { window.orderOut(nil) }
        let recorder = PointerEvents()
        view.terminalDelegate = recorder
        view.allowMouseReporting = true
        for row in 1...view.getTerminal().rows {
            view.feed(text: "\u{1B}[\(row);1H" + String(repeating: "abc def ", count: view.getTerminal().cols / 8))
        }
        try await Task.sleep(for: .milliseconds(50))
        let terminal = view.getTerminal()
        let start = CGPoint(x: view.bounds.width * 0.12, y: view.bounds.height * 0.77)
        let end = CGPoint(x: view.bounds.width * 0.82, y: view.bounds.height * 0.71)
        for strength: Float in [0.02, 0.15] {
            var settings = CRTSettings()
            settings.barrelX = strength
            settings.barrelY = strength
            settings.animated = false
            let map = TerminalPointerMap(settings: settings, time: 0)
            // Independent scalar reference in full-stage coordinates.
            func reference(_ p: CGPoint) -> CGPoint {
                let x = (p.x + 28) / size.width * 2 - 1
                let y = (view.bounds.height - p.y + 22) / size.height * 2 - 1
                let radius = x * x + y * y
                return CGPoint(x: (x * (1 + CGFloat(strength) * radius) + 1) * size.width / 2 - 28,
                               y: view.bounds.height - ((y * (1 + CGFloat(strength) * radius) + 1) * size.height / 2 - 22))
            }
            let sourceStart = reference(start)
            let sourceEnd = reference(end)
            #expect(abs(map.sourcePoint(start, terminalSize: view.bounds.size).x - sourceStart.x) < 0.001)
            for mapped in [false, true] {
                view.pointerMap = mapped ? map : nil
                let first = mapped ? start : sourceStart
                let last = mapped ? end : sourceEnd
                view.selection.active = false
                try dispatchPointer(.leftMouseDown, at: first, to: view, clickCount: 2)
                let word = view.selection.getSelectedText()
                #expect(!word.isEmpty)
                if mapped { #expect(word == recorder.word) } else { recorder.word = word }
                try dispatchPointer(.leftMouseUp, at: first, to: view, clickCount: 2)
                view.selection.active = false
                try dispatchPointer(.leftMouseDown, at: first, to: view)
                try dispatchPointer(.leftMouseDragged, at: first, to: view)
                try dispatchPointer(.leftMouseDragged, at: last, to: view)
                try dispatchPointer(.leftMouseUp, at: last, to: view)
                let selected = view.selection.getSelectedText()
                #expect(!selected.isEmpty)
                if mapped { #expect(selected == recorder.selection) } else { recorder.selection = selected }
            }
            view.feed(text: "\u{1B}[?1003h\u{1B}[?1006h")
            for mapped in [false, true] {
                view.pointerMap = mapped ? map : nil
                let point = mapped ? end : sourceEnd
                recorder.bytes = []
                try dispatchPointer(.leftMouseDown, at: point, to: view)
                try dispatchPointer(.leftMouseDragged, at: point, to: view)
                try dispatchPointer(.leftMouseUp, at: point, to: view)
                try dispatchPointer(.mouseMoved, at: point, to: view)
                #expect(!recorder.bytes.isEmpty)
                if mapped { #expect(recorder.bytes == recorder.referenceBytes) }
                else { recorder.referenceBytes = recorder.bytes }
            }
            view.feed(text: "\u{1B}[?1003l\u{1B}[?1006l")
            // Optimal frame width includes SwiftTerm's reserved scrollbar.
            // Its public caret frame gives the actual single-cell width.
            let col = Int(sourceEnd.x / view.caretFrame.width)
            let row = Int((view.bounds.height - sourceEnd.y) / view.rowHeight)
            view.feed(text: "\u{1B}[\(row + 1);\(col + 1)H\u{1B}]8;;https://example.invalid/target\u{07}X\u{1B}]8;;\u{07}")
            try await Task.sleep(for: .milliseconds(50))
            for mapped in [false, true] {
                view.pointerMap = mapped ? map : nil
                view.selection.active = false
                recorder.links = []
                let point = mapped ? end : sourceEnd
                try dispatchPointer(.leftMouseDown, at: point, to: view, modifiers: .command)
                try dispatchPointer(.leftMouseUp, at: point, to: view, modifiers: .command)
                #expect(recorder.links == ["https://example.invalid/target"])
            }
            #expect(window.firstResponder === view)
            #expect(view.getTerminal() === terminal)
        }
    }

    @Test func pointerMappingSharesWrappedFrameTimeAndNativeResizePolicies() {
        let size = CGSize(width: 2504, height: 680)
        let point = CGPoint(x: 200, y: 100)
        let settings = CRTSettings()
        let map = TerminalPointerMap(settings: settings, time: 81.25)
        let wrapped = TerminalPointerMap(settings: settings, time: 81.25 + CRTEffect.timePeriod)
        #expect(map.sourcePoint(point, terminalSize: size) == wrapped.sourcePoint(point, terminalSize: size))
        let later = TerminalPointerMap(settings: settings, time: 82.25)
        #expect(map.sourcePoint(point, terminalSize: size) != later.sourcePoint(point, terminalSize: size))
        var native = settings
        native.enabled = false
        #expect(TerminalPointerMap(settings: native, time: 81.25).sourcePoint(point, terminalSize: size) == point)
        let resizing = settings.forRendering(scale: 2, liveResize: true)
        #expect(TerminalPointerMap(settings: resizing, time: 81.25).sourcePoint(point, terminalSize: size)
                == TerminalPointerMap(settings: resizing, time: 82.25).sourcePoint(point, terminalSize: size))
    }

    private func dispatchPointer(_ type: NSEvent.EventType, at point: CGPoint, to view: DrumTerminalView,
                                 clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = []) throws {
        let window = try #require(view.window)
        let event = try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                                                  modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil,
                                                  eventNumber: 0, clickCount: clickCount, pressure: 1))
        window.sendEvent(event)
    }

    @Test(arguments: ["A", "界", "e\u{301}"])
    func blockCursorSnapshotsMatchNativeAndRevealTextWhenOff(character: String) async throws {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
        TerminalTheme(font: .monospacedSystemFont(ofSize: 14, weight: .regular),
                      phosphor: .p3Amber).apply(to: view, previous: nil)
        view.hasFocus = true
        view.feed(text: "\u{1B}[2 q\u{1B}[1;1H\(character)\u{1B}[1;1H")
        try await Task.sleep(for: .milliseconds(50))
        let mirror = TerminalMirror()
        mirror.updateCaret(from: view)
        var caret = try #require(mirror.caret)
        let block = try #require(caret.blockImage)
        let native = try #require(view.subviews.first { $0.frame == view.caretFrame && $0 is any CALayerDelegate })
        let layer = try #require(native.layer)
        let scale = NSScreen.main?.backingScaleFactor ?? 1
        let context = try #require(CGContext(data: nil, width: block.width, height: block.height,
                                            bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        // An unattached AppKit layer has no compositor-populated contents.
        // Snapshot the native drawing entry point directly, independently of
        // both the mirror's bitmap and SwiftUI's image presentation.
        let nativeDrawing = try #require(native as? any CALayerDelegate)
        nativeDrawing.draw?(layer, in: context)
        let expected = try #require(context.makeImage())
        #expect(CapturePixels.matches(block, expected, tolerance: 1), "Block must use native glyph layout")
        #expect(caret.rect.width == view.caretFrame.width)
        if character == "界" {
            #expect(caret.rect.width > view.getOptimalFrameSize().width / CGFloat(view.getTerminal().cols) * 1.5)
        }

        // The terminal bitmap contains the text without the layer-backed caret.
        let base = try #require(TerminalBitmapStore().capture(view, scale: scale, liveResize: false))
        caret.rect.origin = .zero
        let cell = try #require(base.cropping(to: CGRect(x: 0, y: 0, width: block.width, height: block.height)))
        let on = try cursorSnapshot(caret, base: cell, scale: scale)
        #expect(CapturePixels.matches(on, expected, tolerance: 1))
        caret.on = false
        let off = try cursorSnapshot(caret, base: cell, scale: scale)
        #expect(CapturePixels.matches(off, cell, tolerance: 1), "Blink-off must reveal the original character")
        #expect(pixels(on) != pixels(off))
        let onPixels = pixels(on)
        let darkPixels = stride(from: 0, to: onPixels.count, by: 4).filter {
            onPixels[$0] < 40 && onPixels[$0 + 1] < 40 && onPixels[$0 + 2] < 40 && onPixels[$0 + 3] > 250
        }
        #expect(!darkPixels.isEmpty, "The focused block must contain contrasting glyph ink")
    }

    @Test func blockGlyphDoesNotChangeBarUnderlineOrUnfocusedStyles() async throws {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
        view.feed(text: "A\u{1B}[1;1H")
        try await Task.sleep(for: .milliseconds(50))
        let mirror = TerminalMirror()
        for style in [CursorStyle.steadyBar, .steadyUnderline, .steadyBlock] {
            for focused in [true, false] {
                view.hasFocus = focused
                view.cursorStyleChanged(source: view.getTerminal(), newStyle: style)
                mirror.updateCaret(from: view)
                let caret = try #require(mirror.caret)
                #expect(caret.style == style)
                #expect(caret.focused == focused)
                #expect((caret.blockImage != nil) == (focused && style == .steadyBlock))
            }
        }
    }

    private func cursorSnapshot(_ caret: TerminalMirror.Caret, base: CGImage, scale: CGFloat) throws -> CGImage {
        let content = Image(decorative: base, scale: scale)
            .overlay(alignment: .topLeading) { CaretOverlay(caret: caret, phosphor: .p3Amber) }
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        return try #require(renderer.cgImage)
    }

    @Test func realTerminalPartialCaptureMatchesFullCapture() throws {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 1280, height: 360))
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        view.nativeForegroundColor = .white
        view.nativeBackgroundColor = .black
        for row in 1...view.getTerminal().rows {
            view.feed(text: "\u{1B}[\(row);1HRow \(row): abcdefghijklmnopqrstuvwxyz 0123456789 ── ✓")
        }
        let scale = NSScreen.main?.backingScaleFactor ?? 1
        let store = TerminalBitmapStore()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        _ = store.capture(view, scale: scale, liveResize: false)
        _ = store.capture(view, scale: scale, liveResize: false)
        let rowHeight = view.rowHeight
        let damage = CGRect(x: 0, y: view.bounds.height - 3 * rowHeight,
                            width: view.bounds.width, height: 3 * rowHeight)
        var fullSeconds = 0.0
        var partialSeconds = 0.0
        for frame in 0..<40 {
            view.feed(text: "\u{1B}[2;1H\u{1B}[2KFrame \(frame): café 界 ── \u{1B}[1mBold\u{1B}[0m")
            store.invalidate(damage)
            let partialStart = CACurrentMediaTime()
            let actual = try #require(store.capture(view, scale: scale, liveResize: false))
            partialSeconds += CACurrentMediaTime() - partialStart
            let fullStart = CACurrentMediaTime()
            view.cacheDisplay(in: view.bounds, to: rep)
            let expected = try #require(rep.cgImage)
            fullSeconds += CACurrentMediaTime() - fullStart
            let matches = pixels(actual) == pixels(expected)
            #expect(matches, "Partial capture diverged from full capture at frame \(frame)")
        }
        for size in [CGSize(width: 960, height: 300), CGSize(width: 1020, height: 340),
                     CGSize(width: 1280, height: 360)] {
            view.setFrameSize(size)
            let actual = try #require(store.capture(view, scale: scale, liveResize: true))
            let reference = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: reference)
            let expected = try #require(reference.cgImage)
            let matches = pixels(actual) == pixels(expected)
            #expect(matches, "Resized terminal capture must match SwiftTerm's full redraw")
        }
        print(String(format: "Drum capture benchmark (40 updates, %dx%d pixels): full %.2f ms, partial %.2f ms",
                     Int(view.bounds.width * scale), Int(view.bounds.height * scale),
                     fullSeconds * 1000, partialSeconds * 1000))
    }

    @Test func sparseTerminalUpdatesMatchUnionCapture() throws {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 1280, height: 360))
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        for row in 1...view.getTerminal().rows {
            view.feed(text: "\u{1B}[\(row);1HRow \(row): abcdefghijklmnopqrstuvwxyz 0123456789 ── ✓")
        }
        let scale = NSScreen.main?.backingScaleFactor ?? 1
        let sparse = TerminalBitmapStore()
        let joined = TerminalBitmapStore()
        for _ in 0..<2 {
            _ = sparse.capture(view, scale: scale, liveResize: false)
            _ = joined.capture(view, scale: scale, liveResize: false)
        }
        let height = view.rowHeight * 3
        let top = CGRect(x: 0, y: view.bounds.height - height, width: view.bounds.width, height: height)
        let bottom = CGRect(x: 0, y: 0, width: view.bounds.width, height: height)
        var sparseSeconds = 0.0
        var joinedSeconds = 0.0
        for frame in 0..<40 {
            view.feed(text: "\u{1B}[1;1HUpdate \(frame)\u{1B}[\(view.getTerminal().rows);1HStatus \(frame)")
            sparse.invalidate(top)
            sparse.invalidate(bottom)
            joined.invalidate(top.union(bottom))
            let sparseStart = CACurrentMediaTime()
            let actual = try #require(sparse.capture(view, scale: scale, liveResize: false))
            sparseSeconds += CACurrentMediaTime() - sparseStart
            let joinedStart = CACurrentMediaTime()
            let reference = try #require(joined.capture(view, scale: scale, liveResize: false))
            joinedSeconds += CACurrentMediaTime() - joinedStart
            #expect(pixels(actual) == pixels(reference))
            #expect(sparse.lastDrawnRects.count == 2)
        }
        print(String(format: "Drum sparse benchmark (40 updates): union %.2f ms, separate %.2f ms, drawn area %.1f%%",
                     joinedSeconds * 1000, sparseSeconds * 1000,
                     sparse.lastDrawnArea / (view.bounds.width * view.bounds.height) * 100))
    }

    /// The graphics chip reads the picture where it was drawn. Any other image is
    /// converted first.
    @Test func theCRTEffectDrawsThePictureLikeAnyOther() throws {
        let view = DrumTerminalView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
        view.feed(text: "plain \u{1B}[1;31mred \u{1B}[42mon green\u{1B}[0m ── ✓ 界\r\n\u{1B}[7mreversed\u{1B}[0m")
        let picture = try #require(TerminalBitmapStore().capture(view, scale: 2, liveResize: false))
        let context = try #require(CGContext(data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        func drawn(_ image: CGImage?) throws -> CGImage {
            var settings = CRTSettings()
            settings.scale = 2
            let renderer = ImageRenderer(content: Image(decorative: try #require(image), scale: 2).crt(settings, time: 0, liveResize: false))
            renderer.scale = 2
            return try #require(renderer.cgImage)
        }
        let result = try drawn(picture)
        #expect(Set(pixels(result)).count > 50, "There is something in it")
        #expect(CapturePixels.matches(result, try drawn(context.makeImage()), tolerance: 1))
    }

    @Test func mirrorTracksInputSelectionResizeAndVisibilityWithoutIdleCaptures() async throws {
        let session = TerminalSession()
        let view = session.view
        // Exercise the real invisible input host without launching a shell.
        view.session = nil
        let window = visibleMirrorWindow()
        let host = TerminalHostView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
        host.attach(view)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        view.session = session
        session.mirror.start(view: view)
        defer {
            session.mirror.stop()
            view.session = nil
            window.close()
        }
        view.feed(text: "First line\r\nSecond line")
        try await Task.sleep(for: .milliseconds(250))
        var first = session.mirror.image
        #expect(first != nil && session.mirror.isVisible)
        #expect(!session.isRunning)
        try await Task.sleep(for: .milliseconds(650))
        #expect(session.mirror.image === first, "An unchanged terminal must not be recaptured")

        view.feed(text: " typed")
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.mirror.image !== first)
        first = nil // Its buffer is free again.
        view.feed(text: " more")
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.mirror.lastDrawnRect.height < view.bounds.height,
                "Typing should preserve SwiftTerm's partial invalidation")
        let beforeSelection = session.mirror.image
        view.selectAll(nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.mirror.image !== beforeSelection, "Keyboard selection must invalidate the mirror")

        window.setContentSize(CGSize(width: 560, height: 280))
        try await Task.sleep(for: .milliseconds(150))
        let resized = try #require(session.mirror.image)
        #expect(resized.width == Int(ceil(view.bounds.width * window.backingScaleFactor)))
        #expect(resized.height == Int(ceil(view.bounds.height * window.backingScaleFactor)))
        window.orderOut(nil)
        let hidden = try await waitUntil { !session.mirror.isVisible }
        #expect(hidden)
        view.feed(text: " hidden output")
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.mirror.image === resized)
        window.orderFront(nil)
        let restored = try await waitUntil { session.mirror.isVisible && session.mirror.image !== resized }
        #expect(restored)
    }

    @Test func movingCursorShowsAtOnceAndThenKeepsBlinking() async throws {
        let session = TerminalSession()
        let view = session.view
        view.session = nil
        let window = visibleMirrorWindow()
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        view.hasFocus = true
        view.session = session
        session.mirror.start(view: view)
        defer {
            session.mirror.stop()
            view.session = nil
            window.close()
        }
        view.prefersStillCursor = false // Whatever this Mac prefers.
        view.feed(text: "text")
        var lastOn = ContinuousClock.now
        func blinksOff() async throws -> Bool {
            if session.mirror.caret?.on != false { lastOn = .now }
            return session.mirror.caret?.on == false
        }
        func waitUntilOff() async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while try await !blinksOff(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            #expect(session.mirror.caret?.on == false, "An idle cursor blinks off")
        }
        for _ in 0..<3 {
            try await waitUntilOff()
            let before = try #require(session.mirror.caret)
            // Well into the dark phase, so the old rhythm would end soon.
            try await Task.sleep(for: TerminalMirror.blinkHalfPeriod * 6 / 10)
            view.feed(text: "\u{1B}[C")
            #expect(try await waitUntil { session.mirror.caret?.rect != before.rect })
            let moved = ContinuousClock.now
            #expect(session.mirror.caret?.on == true, "A cursor that just moved must be visible")
            try await Task.sleep(for: TerminalMirror.blinkHalfPeriod / 2)
            // On a busy machine the sleep can outlast the new phase as well.
            if ContinuousClock.now - moved < TerminalMirror.blinkHalfPeriod * 3 / 4 {
                #expect(session.mirror.caret?.on == true, "The old rhythm must not hide it early")
            }
        }
        // The character under a parked cursor changes its width, not its place.
        let narrow = try #require(session.mirror.caret)
        view.feed(text: "\r\n\u{1B}[5 q界A\r")
        #expect(try await waitUntil {
            guard let caret = session.mirror.caret else { return false }
            return caret.style == .blinkBar && caret.rect.width > narrow.rect.width
        })
        try await waitUntilOff()
        let wide = try #require(session.mirror.caret)
        view.feed(text: "\u{1B}[2P")
        #expect(try await waitUntil { session.mirror.caret?.rect.width != wide.rect.width })
        #expect(session.mirror.caret?.rect.origin == wide.rect.origin)
        // On a busy machine the dark phase can be over by now.
        if ContinuousClock.now - lastOn < TerminalMirror.blinkHalfPeriod { #expect(session.mirror.caret?.on == false) }
    }

    /// The mouse redraws what it selects, everything else the whole view.
    @Test func theCRTPictureShowsASelectionMadeWithoutTheMouse() async throws {
        let session = TerminalSession()
        let view = session.view
        view.session = nil
        let window = visibleMirrorWindow()
        let host = TerminalHostView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
        host.attach(view)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        view.session = session
        session.mirror.start(view: view)
        defer {
            session.mirror.stop()
            view.session = nil
            window.close()
        }
        /// Waits until nothing is left to draw, and compares it with the terminal.
        func picture() async throws -> CGImage {
            for _ in 0..<30 {
                let last = session.mirror.image
                try await Task.sleep(for: .milliseconds(300))
                guard let last, session.mirror.image === last else { continue }
                let all = TerminalBitmapStore().capture(view, scale: session.mirror.scale, liveResize: false)
                #expect(try pixels(last) == pixels(#require(all)))
                return last
            }
            return try #require(nil, "The picture never came to rest")
        }
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        output("text")
        let plain = try await picture()
        view.selectAll()
        #expect(try await pixels(picture()) != pixels(plain))
        view.selection.selectNone()
        #expect(try await pixels(picture()) == pixels(plain))
        // Output ends the selection when it opens another screen. The scroll bar
        // fades out at the same time, and has to wait as well.
        view.selectAll()
        session.mirror.noteScrollActivity()
        session.mirror.refresh()
        let selected = session.mirror.image
        output("\u{1B}[?2026h\u{1B}[?1049h")
        #expect(!view.selection.active)
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.mirror.image === selected || !view.getTerminal().synchronizedOutputActive, "It is still drawing")
        output("\u{1B}[?1049l\u{1B}[?2026l")
        #expect(try await pixels(picture()) == pixels(plain))
        // SwiftTerm draws what comes back for a typed key before the output ends.
        view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        output("x")
        #expect(try await pixels(picture()) != pixels(plain))
    }

    /// As btop does all the time. SwiftTerm then says that it has scrolled, and
    /// the scroll bar needs pictures for two seconds after that.
    @Test func whatAProgramDrawsInOneGoTakesOnePicture() async throws {
        let session = TerminalSession()
        let view = session.view
        view.session = nil
        let window = visibleMirrorWindow()
        let host = TerminalHostView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
        host.setCRTEnabled(true, session: session)
        host.attach(view)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        view.session = session
        session.mirror.start(view: view)
        let drawing = DrawingCounter()
        view.timingObserver = drawing
        defer {
            session.mirror.stop()
            view.session = nil
            window.close()
        }
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        /// How many pictures there are in the next half second.
        func pictures(after action: () -> Void) async throws -> Int {
            try #require(await waitUntil { session.mirror.isVisible && session.mirror.image != nil })
            try await Task.sleep(for: .milliseconds(2_300)) // Any scroll bar has gone.
            drawing.captures = 0
            action()
            try await Task.sleep(for: .milliseconds(500))
            return drawing.captures
        }
        output((0..<100).map { "line \($0)\r\n" }.joined())
        let once = try await pictures { output("\u{1B}[?2026h\u{1B}[HCPU 7%\u{1B}[5HMemory 12%\u{1B}[?2026l") }
        #expect((1...3).contains(once), "\(once)")
        #expect(try await pictures { view.scrollUp(lines: 5) } > 6, "Someone has really scrolled")
        // Some begin the next picture as soon as they have finished one.
        view.scroll(toPosition: 1)
        output("\u{1B}[?2026h")
        try await Task.sleep(for: .milliseconds(100))
        for (count, duration, expected) in [(50, 10, 5...30), (5, 150, 3...5)] {
            drawing.captures = 0
            for frame in 0..<count {
                output("\u{1B}[2J\u{1B}[HFrame \(frame)\u{1B}[?2026l\u{1B}[?2026h\u{1B}[2J")
                try await Task.sleep(for: .milliseconds(duration))
            }
            #expect(expected.contains(drawing.captures), "\(drawing.captures) of \(count) every \(duration) ms")
            #expect(try Set(pixels(#require(session.mirror.image))).count > 2, "Never one that is half done")
        }
        output("\u{1B}[?2026l")
        // A new line at the bottom is not the end of a picture, however long that takes.
        for screen in ["\u{1B}[?1049h", "\u{1B}[?1049l"] {
            output(screen + "\u{1B}[99H\r\n")
            try await Task.sleep(for: .milliseconds(200))
            output("\u{1B}[?2026h\u{1B}[2J\u{1B}[99H\r\n")
            let last = session.mirror.image
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(50))
                output("half\r\n")
            }
            #expect(session.mirror.image === last)
            output("\u{1B}[?2026l")
            #expect(try await waitUntil { session.mirror.image !== last })
        }
        // Without the CRT effect, people see what macOS draws of the terminal itself.
        // With it, that would be for nothing.
        view.needsDisplay = true
        #expect(view.layer?.needsDisplay() == false)
        host.setCRTEnabled(false, session: session)
        for text in ["one", "two"] {
            drawing.nativeDraws = 0
            output(text)
            #expect(try await waitUntil { drawing.nativeDraws > 0 }, "\(text)")
        }
    }

    /// People look there before they open a link, so it has to be the right one.
    @Test func theCRTPictureShowsWhereEachLinkLeads() async throws {
        let session = TerminalSession()
        let view = session.view
        view.session = nil
        let window = visibleMirrorWindow()
        let host = TerminalHostView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
        host.attach(view)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        view.session = session
        session.mirror.start(view: view)
        defer {
            session.mirror.stop()
            view.session = nil
            window.close()
        }
        var links = ["https://example.com/short", "https://example.com/other", "https://example.com/a/longer/one", "https://example.com/b"]
        view.feed(text: "\u{1B}[?25l" + links.map { "\u{1B}]8;;\($0)\u{1B}\\link\u{1B}]8;;\u{1B}\\ " }.joined())
        func command(_ isHeld: Bool) throws {
            view.flagsChanged(with: try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: isHeld ? .command : [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)))
        }
        /// Whether the picture has become what the terminal shows.
        func isUpToDate() async throws -> Bool {
            try await waitUntil {
                guard let image = session.mirror.image, let all = TerminalBitmapStore().capture(view, scale: session.mirror.scale, liveResize: false) else { return false }
                return pixels(image) == pixels(all)
            }
        }
        #expect(try await isUpToDate())
        var (isHeld, looks) = (true, 0)
        view.isCommandHeld = { looks += 1; return isHeld }
        func point(at index: Int, column: CGFloat = 1.5) throws {
            let place = CGPoint(x: (CGFloat(index) * 5 + column) * view.caretFrame.width, y: view.bounds.height - view.rowHeight / 2)
            view.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(place, to: nil), modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
            #expect(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue } == [links[index]])
        }
        func output(_ text: String) { view.dataReceived(slice: Array(text.utf8)[...]) }
        try command(true)
        for index in links.indices {
            try point(at: index)
            #expect(try await isUpToDate(), "\(links[index])")
        }
        // A program puts another address behind the same text, one that is hardly
        // any shorter.
        links[3] = "https://example.com/c"
        output("\u{1B}[1;16H\u{1B}]8;;\(links[3])\u{1B}\\link\u{1B}]8;;\u{1B}\\")
        try await Task.sleep(for: .milliseconds(500))
        try point(at: 3, column: 2.5)
        #expect(try await isUpToDate())
        try await Task.sleep(for: .milliseconds(200))
        let image = session.mirror.image
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.mirror.image === image, "Looking alone takes no picture")
        // The pointer can be back before anyone has looked, with a picture taken in
        // between. There are two of them, so it can come up again later.
        try point(at: 0)
        #expect(try await isUpToDate())
        try await Task.sleep(for: .milliseconds(200))
        try point(at: 1)
        session.mirror.markDirty()
        session.mirror.refresh()
        try point(at: 0)
        for row in 5...7 {
            output("\u{1B}[\(row)Hmore")
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await isUpToDate(), "\(row)")
        }
        // Not while a program is in the middle of its picture, even if the scroll
        // bar keeps the clock awake.
        session.mirror.noteScrollActivity()
        session.mirror.refresh()
        output("\u{1B}[?2026h\u{1B}[5Hhalf")
        let before = session.mirror.image
        try point(at: 2)
        try await Task.sleep(for: .milliseconds(100))
        session.mirror.refresh()
        #expect(session.mirror.image === before || !view.getTerminal().synchronizedOutputActive)
        output("\u{1B}[?2026l")
        #expect(try await isUpToDate())
        try command(false)
        #expect(!view.subviews.contains { $0 is NSTextField })
        #expect(try await isUpToDate())
        // SwiftTerm does not hear of it when someone lets go in the find bar or in
        // another app.
        for isEnabled in [true, false] {
            session.setCRTEnabled(isEnabled)
            (isHeld, looks) = (true, 0)
            try command(true)
            try point(at: 1)
            #expect(try await waitUntil { looks > 0 })
            isHeld = false
            #expect(try await waitUntil { !view.subviews.contains { $0 is NSTextField } }, "CRT effect \(isEnabled)")
            if isEnabled { #expect(try await isUpToDate()) }
        }
    }

    /// SwiftTerm has a thin view of its own for that. The picture gets one as well.
    @Test func theCRTPictureShowsAProgramsProgress() async throws {
        let domain = "drum.progress.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(defaults: defaults), tube = state.addTube(), session = tube.terminal, view = session.view
        view.session = nil
        let window = visibleMirrorWindow()
        let host = TerminalHostView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
        host.attach(view)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        view.session = session
        session.mirror.start(view: view)
        defer {
            session.mirror.stop()
            view.session = nil
            window.close()
        }
        view.feed(text: "\u{1B}[?25l") // The cursor is up there as well.
        func report(_ progress: String) { view.dataReceived(slice: Array("\u{1B}]9;4;\(progress)\u{7}".utf8)[...]) }
        /// The colours of the two points at the top, where the line is.
        func colours(_ image: CGImage?, _ inset: CGPoint = .zero) throws -> [UInt8] {
            let area = CGRect(x: inset.x * 2, y: inset.y * 2, width: view.bounds.width * 2, height: 4)
            return try pixels(#require(image?.cropping(to: area))).enumerated().filter { $0.offset % 4 < 3 }.map(\.element)
        }
        func captured() throws -> [UInt8] { try colours(TerminalBitmapStore().capture(view, scale: 2, liveResize: false)) }
        func picture() throws -> [UInt8] {
            let renderer = ImageRenderer(content: PictureStage(date: .now).environment(state).environment(tube).frame(width: 600, height: 300))
            renderer.scale = 2
            return try colours(renderer.cgImage, CGPoint(x: CRTStage.inset.leading, y: CRTStage.inset.top))
        }
        #expect(try await waitUntil { session.mirror.isVisible && session.mirror.image != nil && session.mirror.caret == nil })
        let nothing = try picture()
        for progress in ["1;20", "1;50", "2;80", "4;30"] {
            report(progress)
            let shown = try picture()
            #expect(try shown != nothing && captured() == nothing, "\(progress): only in the picture")
            session.setCRTEnabled(false)
            #expect(session.mirror.progress == nil, "Nothing to follow then")
            let native = try captured()
            #expect(shown.count == native.count && zip(shown, native).allSatisfy { abs(Int($0) - Int($1)) < 3 }, "\(progress): as SwiftTerm draws it")
            session.setCRTEnabled(true)
        }
        // The picture is at rest, and nothing but the report wakes it.
        try await Task.sleep(for: .milliseconds(500))
        let image = session.mirror.image
        report("3")
        var places: Set<CGFloat> = []
        #expect(try await waitUntil {
            if let progress = session.mirror.progress { places.insert(progress.start) }
            return places.count > 20 && places.max()! - places.min()! > 0.5
        }, "The bar moves: \(places.count)")
        #expect(session.mirror.image === image, "without a new capture")
        let moving = try picture()
        #expect(stride(from: 0, to: moving.count, by: 3).allSatisfy { moving[$0..<$0 + 3].contains { $0 > 20 } }, "along the whole width")
        let start = session.mirror.progress?.start
        for _ in 0..<5 { usleep(9000); report("3") }
        #expect(session.mirror.progress?.start == start, "Only the display's clock looks where it is")
        // It goes by itself when a program says nothing more for 15 seconds, also
        // while there is no picture.
        let line = view.subviews.first { "\(type(of: $0))" == "TerminalProgressBarView" }
        line?.isHidden = true
        #expect(try session.mirror.progress == nil && picture() == nothing)
        report("1;50")
        session.mirror.stop()
        line?.isHidden = true
        session.mirror.start(view: view)
        #expect(session.mirror.progress == nil)
    }

    @Test func scrollingUpLeavesNoCursorOverTheHistory() async throws {
        let session = TerminalSession()
        let view = session.view
        view.session = nil
        let window = visibleMirrorWindow()
        window.contentView = view
        window.orderFrontRegardless()
        view.session = session
        session.mirror.start(view: view)
        defer {
            session.mirror.stop()
            view.session = nil
            window.close()
        }
        /// The screen row that the picture's cursor is on.
        func row() -> CGFloat? { session.mirror.caret.map { $0.rect.minY / view.rowHeight } }
        let last = CGFloat(view.getTerminal().rows - 1)
        view.feed(text: (0..<100).map { "line \($0)\r\n" }.joined() + "typing")
        #expect(try await waitUntil { row() == last })
        view.scroll(toPosition: 0)
        #expect(try await waitUntil { row() == nil }, "Its line is out of sight")
        // Programs hide and show the cursor each time they draw.
        view.feed(text: "\u{1B}[?2026h\u{1B}[?25l\u{1B}[?25h")
        #expect(row() == nil)
        view.feed(text: "x\u{1B}[?2026l")
        try await Task.sleep(for: .milliseconds(100))
        #expect(row() == nil)
        view.scroll(toPosition: 1)
        #expect(try await waitUntil { row() == last })
        // Just out of sight, and then moved back in sight in one go.
        view.scrollUp(lines: 2)
        #expect(try await waitUntil { row() == nil })
        view.feed(text: "\u{1B}[?2026h\u{1B}[?25l\u{1B}[1;1H\u{1B}[?25h")
        #expect(row() == nil, "Nothing of this shows yet")
        view.feed(text: "\u{1B}[?2026l")
        session.mirror.refresh()
        #expect(row() == nil, "SwiftTerm's own cursor is still behind")
        #expect(try await waitUntil { row() == 2 })
        view.scroll(toPosition: 1)
        #expect(try await waitUntil { row() == 0 })
        // Scrolling away is not the program's doing, so it does not wait.
        view.feed(text: "\u{1B}[99;1H")
        #expect(try await waitUntil { row() == last })
        view.feed(text: "\u{1B}[?2026h")
        view.scroll(toPosition: 0)
        session.mirror.refresh()
        #expect(row() == nil)
        view.feed(text: "\u{1B}[?2026l")
        view.scroll(toPosition: 1)
        // Two lines up, the cursor's line is still in sight, two rows lower.
        view.feed(text: "\u{1B}[5;3H")
        #expect(try await waitUntil { row() == 4 })
        view.scrollUp(lines: 2)
        #expect(try await waitUntil { row() == 6 })
    }

    @Test func aMacThatPrefersAStillCursorGetsOneInBothRenderingModes() async throws {
        let session = TerminalSession()
        let view = session.view
        view.session = nil
        let window = visibleMirrorWindow()
        window.contentView = view
        view.session = session
        session.mirror.start(view: view)
        defer {
            session.mirror.stop()
            view.session = nil
            window.close()
        }
        window.orderFrontRegardless()
        /// SwiftTerm draws this one itself while the CRT effect is off.
        func nativeCursorBlinks() -> Bool {
            view.subviews.contains { $0.frame == view.caretFrame && $0.layer?.animationKeys()?.isEmpty == false }
        }
        view.prefersStillCursor = false
        view.feed(text: "a界\u{8}\u{8}")
        let cell = view.getOptimalFrameSize().width / CGFloat(view.getTerminal().cols)
        #expect(try await waitUntil {
            view.caretFrame.width > cell * 1.5 && nativeCursorBlinks() && session.mirror.caret?.on == false
        }, "Both blink over a wide character")
        let wide = view.caretFrame
        view.prefersStillCursor = true
        #expect(session.mirror.caret?.on == true && session.mirror.caret?.blinks == false && !nativeCursorBlinks())
        #expect(try await waitUntil { view.caretFrame == wide && session.mirror.caret?.rect.width == wide.width }, "It stays wide")
        for request in ["1", "3", "5"] {
            view.feed(text: "\u{1B}[\(request) q")
            #expect(!view.cursorBlinks && !nativeCursorBlinks())
        }
        view.prefersStillCursor = false
        #expect(view.cursorStyle == .blinkBar && view.cursorBlinks && nativeCursorBlinks(), "The program's own choice comes back")
        view.dataReceived(slice: Array("\u{1B}[?1000h".utf8)[...])
        view.selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 1, row: 0))
        view.prefersStillCursor = true
        #expect(view.selection.active && view.allowMouseReporting)
        // The Mac's setting changed: read it again.
        let preferred = AccessibilitySettings.prefersNonBlinkingTextInsertionIndicator
        view.prefersStillCursor = !preferred
        NotificationCenter.default.post(name: AccessibilitySettings.prefersNonBlinkingTextInsertionIndicatorDidChangeNotification, object: nil)
        #expect(view.prefersStillCursor == preferred)
    }

    @Test func nativeModePreservesTerminalAndSelectionAndResumesFreshMirror() async throws {
        let session = TerminalSession()
        let view = session.view
        view.session = nil
        let window = visibleMirrorWindow()
        let host = TerminalHostView(frame: CGRect(x: 0, y: 0, width: 480, height: 240))
        host.attach(view)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        view.session = session
        session.mirror.start(view: view)
        defer {
            session.mirror.stop()
            view.session = nil
            window.close()
        }
        view.feed(text: "A selection that survives rendering changes")
        let captured = try await waitUntil { session.mirror.image != nil }
        #expect(captured)
        view.selectAll(nil)
        let selected = view.selection.getSelectedText()
        #expect(!selected.isEmpty)
        let terminal = view.getTerminal()
        host.setCRTEnabled(false, session: session)
        #expect(host.alphaValue == 1)
        #expect(!session.mirror.isEnabled)
        #expect(view.selection.getSelectedText() == selected)
        #expect(view.getTerminal() === terminal)
        #expect(window.firstResponder === view)
        #expect(view.superview === host)
        let priorImage = session.mirror.image
        let priorCaret = session.mirror.caret
        view.feed(text: " native output")
        view.needsDisplay = true
        session.mirror.noteScrollActivity()
        session.noteChanged(rows: 0...1)
        try await Task.sleep(for: .milliseconds(600))
        #expect(session.mirror.image === priorImage, "Native mode must not capture output or scrollbars")
        #expect(session.mirror.caret == priorCaret, "Native mode must not animate the mirrored cursor")
        #expect(session.flashes.isEmpty)
        window.setContentSize(CGSize(width: 520, height: 260))
        host.setCRTEnabled(true, session: session)
        let resumed = try await waitUntil { session.mirror.image !== priorImage }
        #expect(resumed)
        #expect(host.alphaValue == 0)
        #expect(view.getTerminal() === terminal)
        #expect(!session.isRunning, "Switching rendering mode must not launch a shell")
        let image = try #require(session.mirror.image)
        #expect(image.width == Int(ceil(view.bounds.width * window.backingScaleFactor)))
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        // The Generic RGB reference takes an extra 8-bit color conversion;
        // its rounding may differ from direct sRGB capture by one channel value.
        #expect(CapturePixels.matches(image, try #require(rep.cgImage), tolerance: 1))
    }

    /// These checks require a real visible window. Ordinary inactive windows
    /// can remain occluded by the desktop; keep only this test-owned panel above
    /// normal windows, without mocking visibility or changing user preferences.
    private func visibleMirrorWindow() -> TestWindow {
        let window = TestWindow(contentRect: CGRect(x: 100, y: 100, width: 480, height: 240),
                                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.level = .floating
        if let screen = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(CGPoint(x: screen.maxX - window.frame.width - 24,
                                          y: screen.maxY - window.frame.height - 24))
        }
        return window
    }

    @Test func liveResizePolicyIsTemporaryAndRestoresAnimation() {
        let settings = CRTSettings()
        let resizing = settings.forRendering(scale: 2, liveResize: true)
        #expect(!resizing.isWobbling)
        #expect(resizing.scale == 2)
        #expect(resizing.phosphor == settings.phosphor)
        #expect(settings.isWobbling)
        #expect(settings.forRendering(scale: 1, liveResize: false) == settings)
        let session = TerminalSession()
        session.view.viewWillStartLiveResize()
        #expect(session.mirror.isLiveResizing)
        session.noteChanged(rows: 0...1)
        #expect(session.flashes.isEmpty)
        session.view.viewDidEndLiveResize()
        #expect(!session.mirror.isLiveResizing)
    }

    @Test func animationStopsWhenThereIsNoWobble() {
        var settings = CRTSettings()
        #expect(settings.isWobbling)
        settings.wobble = 0
        #expect(!settings.isWobbling)
        settings.wobble = 0.01
        settings.enabled = false
        #expect(!settings.isWobbling)
        settings.enabled = true
        settings.animated = false
        #expect(!settings.isWobbling)
    }

    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func pixels(_ image: CGImage) -> [UInt8] {
        CapturePixels.rgba(image)
    }
}

@MainActor
private final class PointerEvents: NSObject, @MainActor TerminalViewDelegate {
    var bytes: [UInt8] = []
    var referenceBytes: [UInt8] = []
    var links: [String] = []
    var selection = ""
    var word = ""
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) { bytes.append(contentsOf: data) }
    func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) { links.append(link) }
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}

@MainActor private final class DrawingCounter: TerminalTimingObserver {
    var (captures, nativeDraws) = (0, 0)
    func receivedOutput(start: TimeInterval, end: TimeInterval) {}
    func captured(start: TimeInterval, end: TimeInterval, drawnArea: CGFloat) { captures += 1 }
    func nativeDrawStarted(at time: TimeInterval) { nativeDraws += 1 }
    func resized(start: TimeInterval, end: TimeInterval) {}
}
