import AppKit
import VideoToolbox

/// Reusable buffers that the graphics chip can read as they are. SwiftUI converts
/// and copies any other picture for each frame, on many threads, which takes ten
/// times as long as drawing it. Each remembers all damage since it was last drawn
/// into, so alternating buffers never resurrects an older line of text.
@MainActor
final class TerminalBitmapStore {
    private struct Slot {
        var buffer: CVPixelBuffer?
        /// Shows what is in the buffer. As long as anyone has it, that has to stay.
        weak var image: CGImage?
        var damage: [CGRect] = []
        var redrawAll = true
    }

    /// The one that was used last is last. Two are usually enough.
    private var slots: [Slot] = []
    private static let maxSlots = 4
    private var bounds = CGRect.zero
    private var scale: CGFloat = 0
    private(set) var allocationCount = 0
    private(set) var lastDrawnRects: [CGRect] = []
    var lastDrawnRect: CGRect { lastDrawnRects.reduce(CGRect.null) { $0.union($1) } }
    var lastDrawnArea: CGFloat { lastDrawnRects.reduce(0) { $0 + $1.width * $1.height } }

    func invalidate(_ rect: CGRect? = nil) {
        for i in slots.indices {
            guard !slots[i].redrawAll else { continue }
            // AppKit means everything by an infinite rectangle.
            if let rect, !rect.isInfinite {
                Self.add(rect, to: &slots[i].damage)
                // Bound bookkeeping for highly fragmented output.
                if slots[i].damage.count <= 16 { continue }
            }
            slots[i].damage.removeAll(keepingCapacity: true)
            slots[i].redrawAll = true
        }
    }

    /// Images that were handed out keep their buffers.
    func release() { slots.removeAll() }

    func capture(_ view: NSView, scale: CGFloat, liveResize: Bool) -> CGImage? {
        let bounds = view.bounds
        guard scale > 0, bounds.width >= 1, bounds.height >= 1 else { return nil }
        let width = Int(ceil(bounds.width * scale))
        let height = Int(ceil(bounds.height * scale))
        let scaleChanged = self.scale != scale
        if self.bounds != bounds || scaleChanged {
            self.bounds = bounds
            self.scale = scale
            invalidate()
        }

        if slots.count == Self.maxSlots, slots.allSatisfy({ $0.image != nil }) { slots.removeFirst() }
        var slot = slots.firstIndex { $0.image == nil }.map { slots.remove(at: $0) } ?? Slot()
        defer { slots.append(slot) }
        // Keep spare capacity during a drag. Afterward return to exact size.
        let fits = slot.buffer.map {
            let (hasWidth, hasHeight) = (CVPixelBufferGetWidth($0), CVPixelBufferGetHeight($0))
            return liveResize ? hasWidth >= width && hasHeight >= height : hasWidth == width && hasHeight == height
        } ?? false
        if !fits {
            slot = Slot(buffer: Self.makeBuffer(width: liveResize ? Self.capacity(for: width) : width,
                                                height: liveResize ? Self.capacity(for: height) : height))
            allocationCount += 1
        }

        guard let buffer = slot.buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        var isLocked = true
        defer { if isLocked { CVPixelBufferUnlockBaseAddress(buffer, []) } }
        let bufferHeight = CVPixelBufferGetHeight(buffer)
        guard let bitmap = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: CVPixelBufferGetWidth(buffer), height: bufferHeight,
                                     bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: Self.colorSpace,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        bitmap.scaleBy(x: scale, y: scale)
        let context = NSGraphicsContext(cgContext: bitmap, flipped: false)
        let damage = slot.redrawAll ? [bounds] : slot.damage
        // Align outwards to device pixels; the terminal supplies glyph-safe
        // dirty rectangles, including dependencies between double-height rows.
        var drawRects: [CGRect] = []
        for region in damage {
            let damage = region.intersection(bounds)
            guard !damage.isNull, !damage.isEmpty else { continue }
            let pixels = CGRect(x: damage.minX * scale, y: damage.minY * scale,
                                width: damage.width * scale, height: damage.height * scale).integral
            let drawRect = CGRect(x: pixels.minX / scale, y: pixels.minY / scale,
                              width: pixels.width / scale, height: pixels.height / scale)
                .intersection(bounds)
            Self.add(drawRect, to: &drawRects)
        }
        if drawRects.reduce(0, { $0 + $1.width * $1.height }) >= bounds.width * bounds.height * 0.65 {
            drawRects = [bounds]
        }
        for drawRect in drawRects {
            // Unlike cacheDisplay(in:to:), this preserves the dirty rectangle's
            // origin in the backing store instead of moving it to (0, 0).
            context.cgContext.saveGState()
            context.cgContext.clip(to: drawRect)
            context.cgContext.clear(drawRect)
            // Not part of the saved state. Text in a view on top, such as the address
            // of a link, leaves it upside down for the next region.
            context.cgContext.textMatrix = .identity
            view.displayIgnoringOpacity(drawRect, in: context)
            context.cgContext.restoreGState()
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        isLocked = false
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        guard let image else { return nil }
        slot.image = image
        slot.damage.removeAll(keepingCapacity: true)
        slot.redrawAll = false
        lastDrawnRects = drawRects
        // The part has the whole image.
        return bufferHeight == height && CVPixelBufferGetWidth(buffer) == width ? image
            : image.cropping(to: CGRect(x: 0, y: bufferHeight - height, width: width, height: height))
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &buffer)
        if let buffer { CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, colorSpace, .shouldPropagate) }
        return buffer
    }

    /// Merge only when the bounding box costs no more than drawing separately.
    /// In particular, a narrow scrollbar must not expand a row update to the
    /// entire viewport. Overlapping regions are safe: each is cleared and drawn.
    private static func add(_ rect: CGRect, to regions: inout [CGRect]) {
        guard !rect.isNull, !rect.isEmpty else { return }
        var merged = rect
        var i = 0
        while i < regions.count {
            let other = regions[i]
            let union = merged.union(other)
            if union.width * union.height <= merged.width * merged.height + other.width * other.height {
                merged = union
                regions.remove(at: i)
                i = 0
            } else {
                i += 1
            }
        }
        regions.append(merged)
    }

    private static func capacity(for pixels: Int) -> Int {
        ((pixels + 255) / 256) * 256
    }
}
