import AppKit
import SwiftTerm
import Testing
@testable import Drum

/// Any text file and any server can contain this. A crash or a full memory ends
/// all that runs in the terminal.
@Suite(.serialized) @MainActor
struct HostileOutputTests {
    private let session = TerminalSession { _, _ in }
    private let sent = SentKeys()
    private var terminal: Terminal { session.view.getTerminal() }

    init() {
        session.view.setFrameSize(NSSize(width: 800, height: 400))
        session.view.terminalDelegate = sent
    }

    private func output(_ text: String) { session.view.dataReceived(slice: Array(text.utf8)[...]) }

    @Test func thereIsNoColourBeforeTheFirst() {
        output("\u{1B}]104;-1\u{7}still here")
        #expect(terminal.bufferLine(atRow: 0)?.translateToString(trimRight: true) == "still here")
    }

    /// It needs two columns. Another window size reads as far as the lines say.
    @Test func aWideCharacterInTheLastColumnStaysInItsLine() throws {
        output("\u{1B}[?69h\u{1B}[670s\u{1B}[F😀\n")
        for width in [800, 400] {
            session.view.setFrameSize(NSSize(width: width, height: 400))
            for row in 0..<terminal.rows {
                let line = try #require(terminal.bufferLine(atRow: row))
                #expect(line.getTrimmedLength() <= line.count, "\(row) at \(width)")
            }
        }
    }

    /// Both kinds of image can ask for more memory than there is.
    @Test func imagesHaveLimits() {
        func shows(_ image: String) -> Bool {
            output("\u{1B}c\(image)\u{1B}\\")
            return terminal.buffer.hasAnyImages
        }
        func sixel(_ columns: Int, bands: Int) -> String { "\u{1B}Pq#0" + String(repeating: "!\(columns)~-", count: bands) }
        #expect(shows(sixel(50, bands: 6)) && !shows(sixel(5000, bands: 600)))
        func placed(_ columns: Int, _ rows: Int) -> String { "\u{1B}_Ga=T,f=24,s=1,v=1,c=\(columns),r=\(rows),i=1;AAAA" }
        #expect(shows(placed(5, 4)) && !sent.text.contains("EINVAL"))
        // Too many columns, and then too many pixels.
        for (columns, rows) in [(5000, 1), (4000, 40)] {
            sent.bytes = []
            #expect(!shows(placed(columns, rows)) && sent.text.contains("i=1;EINVAL"))
        }
    }

    @Test func imagesComeFromTheOutputAndNotFromFiles() throws {
        let pixel = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32)?.representation(using: .png, properties: [:]))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tty-graphics-protocol-\(UUID().uuidString).png")
        try pixel.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for medium in ["f", "t"] { output("\u{1B}_Ga=T,f=100,t=\(medium),i=1;\(Data(file.path.utf8).base64EncodedString())\u{1B}\\") }
        #expect(!sent.text.contains("OK") && FileManager.default.fileExists(atPath: file.path))
        output("\u{1B}_Ga=T,f=100,i=2;\(pixel.base64EncodedString())\u{1B}\\")
        #expect(sent.text.contains("i=2;OK"))
    }
}
