import AppKit
import Testing
import Vision
@testable import ContextLens

/// When Accessibility has no text at the pointer, the word under it is read off the screen.
@Suite struct OCRPointerTests {
    /// Draws lines of text the way they'd be on screen and reads them with Vision, placed at `origin`.
    func ocr(_ lines: [(String, CGFloat)], origin: CGPoint) -> ScreenOCR {
        let size = CGSize(width: 640, height: 180)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        ctx.cgContext.translateBy(x: 0, y: size.height)
        ctx.cgContext.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
        NSColor.white.setFill()
        CGRect(origin: .zero, size: size).fill()
        for (text, y) in lines {
            (text as NSString).draw(at: CGPoint(x: 20, y: y),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: rep.cgImage!).perform([req])
        return ScreenOCR(lines: (req.results ?? []).compactMap { $0.topCandidates(1).first }.map { .init(text: $0.string, candidate: $0) },
                         area: CGRect(origin: origin, size: size))
    }

    let page = [("Ahamingo is a menu bar app for macOS.", CGFloat(30)),
                ("Point at a word and press the shortcut.", CGFloat(80)),
                ("Cards follow the tab they came from.", CGFloat(130))]

    @Test func findsTheWordAndLineUnderThePointer() throws {
        let o = ocr(page, origin: CGPoint(x: 1000, y: 400))
        // "shortcut." sits near the end of the middle line; text is 16pt, line top at y=80.
        let line = try #require(o.lines.first { $0.text.contains("shortcut") })
        let s = line.candidate.string
        let r = try #require(s.range(of: "shortcut"))
        let b = try #require(try? line.candidate.boundingBox(for: r)).boundingBox
        let x = 1000 + b.midX * 640, y = 400 + (1 - b.midY) * 180
        let hit = try #require(o.hit(at: CGPoint(x: x, y: y)))
        #expect(hit.word == "shortcut")
        #expect(hit.line.contains("Point at a word"))
        #expect(hit.nearby.contains("menu bar") && hit.nearby.contains("Cards follow"))
    }

    @Test func betweenLinesGivesTheLineButNoWord() throws {
        let o = ocr(page, origin: .zero)
        let hit = try #require(o.hit(at: CGPoint(x: 120, y: 112)))   // in the gap below the middle line
        #expect(hit.word == nil)
        #expect(!hit.line.isEmpty)
    }

    @Test func farFromAnyTextGivesNothing() {
        let o = ocr([("Only one line up here.", 10)], origin: .zero)
        #expect(o.hit(at: CGPoint(x: 600, y: 170)) == nil)
    }
}
