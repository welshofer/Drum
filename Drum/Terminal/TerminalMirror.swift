import AppKit
import Observation
import QuartzCore
import SwiftTerm
import os

/// The AppKit terminal stays outside the SwiftUI shader chain for input.
/// This mirror redraws its invalidated regions into reusable bitmaps, at the
/// display's cadence. Its clock sleeps entirely when no pixels need changing.
@MainActor @Observable
final class TerminalMirror {
    struct Caret: Equatable {
        /// Points, origin top-left, matching the published image.
        var rect: CGRect
        var style: CursorStyle
        var focused: Bool
        var blinks: Bool
        var on = true
        /// SwiftTerm's own block and contrasting glyph, including font fallback
        /// and wide/combined characters. Immutable so blinking needs no capture.
        var blockImage: CGImage?
    }

    /// How far a program is, in parts of the width.
    struct Progress: Equatable {
        var start: CGFloat
        var width: CGFloat
        var colour: CGColor
        /// Only behind a bar that goes back and forth, when a program cannot say.
        var track: CGColor?
    }

    private(set) var image: CGImage?
    private(set) var scale: CGFloat = 1
    private(set) var caret: Caret?
    private(set) var progress: Progress?
    private(set) var isVisible = false
    private(set) var isLiveResizing = false
    @ObservationIgnored private(set) var isEnabled = true

    @ObservationIgnored private weak var view: DrumTerminalView?
    @ObservationIgnored private var dirty = true
    /// Dirty as well, but a program may first finish what it draws in one go.
    @ObservationIgnored private var waiting = false
    @ObservationIgnored private(set) var isCapturing = false
    /// When a program had finished something that is in no picture yet.
    @ObservationIgnored private var finished: CFTimeInterval?
    @ObservationIgnored private var clock: TerminalDisplayClock?
    @ObservationIgnored private var windowObserver: TerminalWindowObserver?
    @ObservationIgnored private var blink: Task<Void, Never>?
    @ObservationIgnored private let bitmaps = TerminalBitmapStore()
    @ObservationIgnored private var scrollerDeadline: CFTimeInterval = 0
    @ObservationIgnored private var nextScrollerRefresh: CFTimeInterval = 0
    @ObservationIgnored private var resizeInterval: OSSignpostIntervalState?
    /// SwiftTerm shows progress in a thin view on top, which changes, moves and goes
    /// without a word to the one below. Captures leave it out: each is a whole
    /// picture, and would show a moving bar where it rests.
    @ObservationIgnored private weak var progressLine: NSView?
    @ObservationIgnored private var progressVisibility: NSKeyValueObservation?
    @ObservationIgnored private var nextProgressUpdate: CFTimeInterval = 0
    /// Where a link leads, as in the picture.
    @ObservationIgnored private var linkLabel: (text: String, frame: CGRect)?
    private static let signposter = OSSignposter(subsystem: "com.welshofer.Drum", category: "Rendering")
    var lastDrawnRect: CGRect { bitmaps.lastDrawnRect }

    static let blinkHalfPeriod: Duration = .milliseconds(250)

    isolated deinit { clock?.stop(); blink?.cancel() }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        progressLine?.alphaValue = enabled ? 0 : 1
        updateProgress()
        scrollerDeadline = 0
        if enabled { markDirty() }
        refreshVisibility()
        updateBlink()
    }

    func setLiveResizing(_ resizing: Bool) {
        guard isLiveResizing != resizing else { return }
        isLiveResizing = resizing
        if resizing {
            resizeInterval = Self.signposter.beginInterval("Terminal live resize")
        } else {
            if let resizeInterval {
                Self.signposter.endInterval("Terminal live resize", resizeInterval)
            }
            resizeInterval = nil
            markDirty()
        }
    }

    func markDirty(_ rect: CGRect? = nil, canWait: Bool = false) {
        guard isEnabled, !isCapturing else { return }
        bitmaps.invalidate(rect)
        if canWait { waiting = true } else { dirty = true }
        clock?.setPaused(!isVisible)
    }

    /// Something may have changed without a word.
    func look() { clock?.setPaused(!isEnabled || !isVisible) }

    /// NSScroller's auto-hide animation invalidates its own layer, not its
    /// parent. Sample just that strip briefly after scrolling, never at idle.
    func noteScrollActivity() {
        guard isEnabled else { return }
        scrollerDeadline = CACurrentMediaTime() + 2
        nextScrollerRefresh = 0
        markDirty(canWait: true)
    }

    /// A program has finished what it draws in one go. SwiftTerm and the clock show
    /// that a moment later, but not if it is drawing again by then. For a program
    /// without pauses that would be never, so take its picture right now.
    func noteFinishedDrawing() {
        guard isEnabled, isVisible, let view, !view.getTerminal().synchronizedOutputActive else { return }
        let now = CACurrentMediaTime()
        if let finished {
            guard now - finished > 0.035 else { return } // Two frames, and a little.
            bitmaps.invalidate()
            capture(view)
        }
        finished = now
    }

    /// Only output changes the line. SwiftTerm hides it by itself, too, when no
    /// more comes.
    func updateProgress() {
        var next: Progress?
        if isEnabled, let progressLine, !progressLine.isHidden, let layers = progressLine.layer?.sublayers, layers.count == 2,
           let colour = layers[1].backgroundColor, layers[0].bounds.width > 0 {
            let (track, bar) = (layers[0], layers[1])
            // Only the clock asks where a moving one is, however much a program prints.
            next = Progress(start: track.isHidden ? 0 : progress?.start ?? 0, width: bar.frame.width / track.bounds.width, colour: colour,
                            track: track.isHidden ? nil : track.backgroundColor)
        }
        if progress != next { progress = next }
        if next?.track != nil, isVisible { clock?.setPaused(false) }
    }

    func updateCaret(from view: DrumTerminalView) {
        guard isEnabled else { return }
        let frame = view.caretFrame
        let row = view.cursorRow
        // SwiftTerm moves its own cursor a moment after the buffer, and not at
        // all while a program draws in one go. It reports when it has.
        if view.cursorShown, let row,
           abs(view.bounds.height - frame.maxY - CGFloat(row) * view.rowHeight) > 1 { return }
        var next: Caret?
        if view.cursorShown, row != nil, frame.width > 0, frame.height > 0, frame.intersects(view.bounds) {
            let flipped = CGRect(x: frame.minX, y: view.bounds.height - frame.maxY,
                                 width: frame.width, height: frame.height)
            let blinking = view.hasFocus && view.cursorBlinks
            // A moving cursor stays visible: show it now and restart its blink.
            // Its width alone can change with the character under it.
            let moved = caret?.rect.origin != flipped.origin
            if moved {
                blink?.cancel()
                blink = nil
            }
            next = Caret(rect: flipped, style: view.cursorStyle, focused: view.hasFocus,
                         blinks: view.cursorBlinks, on: blinking && !moved ? caret?.on ?? true : true,
                         blockImage: blockImage(from: view, frame: frame))
        }
        if caret != next { caret = next }
        updateBlink()
    }

    private func blockImage(from view: DrumTerminalView, frame: CGRect) -> CGImage? {
        guard view.hasFocus, view.cursorStyle == .blinkBlock || view.cursorStyle == .steadyBlock,
              let nativeCaret = view.subviews.first(where: {
                  $0.frame == frame && $0 is any CALayerDelegate
              }), let layer = nativeCaret.layer,
              let renderer = nativeCaret as? any CALayerDelegate else { return nil }
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        guard let context = CGContext(data: nil, width: Int(ceil(frame.width * scale)),
                                      height: Int(ceil(frame.height * scale)), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        // The native caret is the layer-backed child at the public caretFrame.
        // Invoke its drawing delegate directly: layer opacity belongs to native
        // blinking, whereas the mirror owns its independent on/off phase.
        renderer.draw?(layer, in: context)
        return context.makeImage()
    }

    func start(view: DrumTerminalView) {
        stop()
        guard let window = view.window else { return }
        self.view = view
        setLiveResizing(view.inLiveResize)
        clock = TerminalDisplayClock(window: window, mirror: self)
        windowObserver = TerminalWindowObserver(window: window, mirror: self)
        progressLine = view.subviews.first { "\(type(of: $0))" == "TerminalProgressBarView" }
        progressLine?.alphaValue = isEnabled ? 0 : 1
        progressVisibility = progressLine?.observe(\.isHidden) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateProgress() }
        }
        updateProgress()
        refreshVisibility()
        markDirty()
    }

    func stop() {
        setLiveResizing(false)
        clock?.stop()
        clock = nil
        windowObserver = nil
        progressVisibility = nil
        blink?.cancel()
        blink = nil
        view = nil
        isVisible = false
        scrollerDeadline = 0
    }

    func refreshVisibility() {
        guard let view, let window = view.window else { return }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        if isVisible != visible {
            isVisible = visible
            // Tabs in the background keep only the picture that they come back with.
            if visible { markDirty() } else { bitmaps.release() }
        }
        clock?.setPaused(!isEnabled || !visible || isIdle(at: CACurrentMediaTime()))
        updateCaret(from: view)
    }

    /// Called in common run-loop modes, including live resize and selection.
    func refresh() {
        guard isEnabled, isVisible, let view else { clock?.setPaused(true); return }
        guard let window = view.window, window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible) else {
            refreshVisibility()
            return
        }
        let now = CACurrentMediaTime()
        if scrollerDeadline > now, now >= nextScrollerRefresh {
            for scroller in view.subviews.compactMap({ $0 as? NSScroller }) {
                markDirty(scroller.frame, canWait: true)
            }
            nextScrollerRefresh = now + 1 / 30
        }
        if progress?.track != nil, now >= nextProgressUpdate, let progressLine, let bar = progressLine.layer?.sublayers?.last?.presentation() {
            progress?.start = bar.frame.minX / progressLine.bounds.width
            nextProgressUpdate = now + 1 / 30
        }
        // Right before a capture, so that the label is never older than the rest.
        let label = view.linkLabel.map { (text: $0.stringValue, frame: $0.frame) }
        if label?.text != linkLabel?.text { markDirty((label?.frame ?? .null).union(linkLabel?.frame ?? .null), canWait: true) }
        linkLabel = label
        if dirty || waiting && !view.getTerminal().synchronizedOutputActive { capture(view) }
        clock?.setPaused(isIdle(at: now))
    }

    private func isIdle(at now: CFTimeInterval) -> Bool {
        !dirty && !waiting && scrollerDeadline <= now && progress?.track == nil
    }

    private func capture(_ view: DrumTerminalView) {
        guard let window = view.window, view.bounds.width >= 1, view.bounds.height >= 1 else { return }
        isCapturing = true
        defer { isCapturing = false }
        let interval = Self.signposter.beginInterval("Terminal capture")
        defer { Self.signposter.endInterval("Terminal capture", interval) }
        let scale = window.backingScaleFactor
        let observer = view.timingObserver
        let start = observer == nil ? 0 : CACurrentMediaTime()
        if let image = bitmaps.capture(view, scale: scale, liveResize: isLiveResizing) {
            self.image = image
            if self.scale != scale { self.scale = scale }
            dirty = false
            waiting = false
            finished = nil
            observer?.captured(start: start, end: CACurrentMediaTime(), drawnArea: bitmaps.lastDrawnArea)
        }
        updateCaret(from: view)
    }

    private func updateBlink() {
        guard isEnabled, isVisible, let caret, caret.focused, caret.blinks else {
            blink?.cancel()
            blink = nil
            return
        }
        guard blink == nil else { return }
        blink = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.blinkHalfPeriod)
                guard !Task.isCancelled, let self, var caret = self.caret else { return }
                caret.on.toggle()
                self.caret = caret
            }
        }
    }
}
