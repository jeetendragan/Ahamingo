import AppKit
import ScreenCaptureKit
import Vision

/// Reads the words on screen with Vision, for apps whose accessibility text has no positions
/// (Chrome answers every bounds query with an empty rect). Needs Screen Recording.
struct ScreenOCR: @unchecked Sendable {
    struct Line {
        let text: String
        let candidate: VNRecognizedText
    }
    let lines: [Line]
    /// The captured screen area (top-left coordinates), which Vision's normalized boxes map onto.
    let area: CGRect

    /// Captures `rect` (top-left screen coordinates, leaving our own windows out) and reads its text.
    static func read(_ rect: CGRect) async -> ScreenOCR? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let mid = CGPoint(x: rect.midX, y: rect.midY)
            guard let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(mid) })
                    ?? content.displays.first else { return nil }
            let bounds = CGDisplayBounds(display.displayID)
            let area = rect.intersection(bounds)
            guard !area.isNull, area.width > 20, area.height > 20 else { return nil }

            let myPID = ProcessInfo.processInfo.processIdentifier
            let mine = content.applications.filter { $0.processID == myPID }
            let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
            let scale = CGFloat(filter.pointPixelScale)
            let config = SCStreamConfiguration()
            config.sourceRect = area.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            config.width = Int(area.width * scale)
            config.height = Int(area.height * scale)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            let lines = (request.results ?? []).compactMap { obs -> Line? in
                guard let c = obs.topCandidates(1).first else { return nil }
                return Line(text: c.string, candidate: c)
            }
            return ScreenOCR(lines: lines, area: area)
        } catch {
            lensLog.error("ocr failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Screen rects (top-left coordinates) of `term`: on one line, or wrapped over two.
    func locate(_ term: String, avoiding taken: [CGRect] = []) -> [CGRect]? {
        let free: ([CGRect]) -> Bool = { rs in !rs.contains { r in taken.contains { $0.intersects(r) } } }
        for line in lines {
            for r in Self.wholeWordRanges(of: term, in: line.text) {
                if let box = rect(of: r, in: line), free([box]) { return [box] }
            }
        }
        // Wrapped: the first words end one line, the rest start the next.
        let words = term.split(separator: " ").map(String.init)
        guard words.count > 1 else { return nil }
        for (i, line) in lines.enumerated() where i + 1 < lines.count {
            for k in 1..<words.count {
                let head = words[..<k].joined(separator: " "), tail = words[k...].joined(separator: " ")
                let a = line.text, b = lines[i + 1].text
                guard a.trimmingCharacters(in: .whitespaces).lowercased().hasSuffix(head.lowercased()),
                      b.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix(tail.lowercased()),
                      let ra = a.range(of: head, options: [.caseInsensitive, .backwards]),
                      let rb = b.range(of: tail, options: .caseInsensitive),
                      let boxA = rect(of: ra, in: line),
                      let boxB = rect(of: rb, in: lines[i + 1]), free([boxA, boxB]) else { continue }
                return [boxA, boxB]
            }
        }
        return nil
    }

    /// Vision boxes whole tokens ("Bezos," with its comma), so measure the whitespace-delimited
    /// span and trim the punctuation around the term off its edges.
    private func rect(of range: Range<String.Index>, in line: Line) -> CGRect? {
        let text = line.candidate.string
        var lo = range.lowerBound, hi = range.upperBound
        while lo > text.startIndex, !text[text.index(before: lo)].isWhitespace { lo = text.index(before: lo) }
        while hi < text.endIndex, !text[hi].isWhitespace { hi = text.index(after: hi) }
        guard let obs = try? line.candidate.boundingBox(for: lo..<hi) else { return nil }
        let n = obs.boundingBox   // normalized, bottom-left origin
        var rect = CGRect(x: area.minX + n.minX * area.width,
                          y: area.minY + (1 - n.maxY) * area.height,
                          width: n.width * area.width, height: n.height * area.height)
        // Character widths: letters count 1, punctuation about half.
        func weight(_ s: Substring) -> CGFloat { s.reduce(0) { $0 + (($1.isLetter || $1.isNumber) ? 1 : 0.45) } }
        let total = weight(text[lo..<hi])
        if total > 0 {
            let per = rect.width / total
            let lead = weight(text[lo..<range.lowerBound]) * per, trail = weight(text[range.upperBound..<hi]) * per
            rect = CGRect(x: rect.minX + lead, y: rect.minY, width: rect.width - lead - trail, height: rect.height)
        }
        guard rect.width > 2, rect.height > 4, rect.height < 120 else { return nil }
        return rect
    }

    private static func wholeWordRanges(of term: String, in text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var from = text.startIndex
        while let r = text.range(of: term, options: .caseInsensitive, range: from..<text.endIndex) {
            let before = r.lowerBound > text.startIndex ? text[text.index(before: r.lowerBound)] : " "
            let after = r.upperBound < text.endIndex ? text[r.upperBound] : " "
            if !before.isLetter && !before.isNumber && !after.isLetter && !after.isNumber { out.append(r) }
            from = r.upperBound
        }
        return out
    }
}

// MARK: - The text under the pointer, when Accessibility has none

extension ScreenOCR {
    struct Hit {
        let word: String?
        /// The line the pointer is on.
        let line: String
        /// That line with its neighbours, top to bottom.
        let nearby: String
    }

    /// For pages whose accessibility text has no positions (embedded frames in Chrome, canvases):
    /// reads a strip around the pointer and returns the word and line under it.
    static func text(at point: CGPoint) async -> Hit? {
        let rect = CGRect(x: point.x - 320, y: point.y - 90, width: 640, height: 180)
        guard let ocr = await read(rect) else { return nil }
        return ocr.hit(at: point)
    }

    func hit(at point: CGPoint) -> Hit? {
        // Lines with their screen boxes, top to bottom.
        let boxed: [(Line, CGRect)] = lines.compactMap { line in
            let s = line.candidate.string
            guard let b = try? line.candidate.boundingBox(for: s.startIndex..<s.endIndex) else { return nil }
            return (line, screenRect(b.boundingBox))
        }.sorted { $0.1.minY < $1.1.minY }
        // The line under the pointer, else the nearest one within a line's height or so.
        let scored = boxed.enumerated().map { i, lb -> (Int, CGFloat) in
            let r = lb.1
            let dy = point.y < r.minY ? r.minY - point.y : point.y > r.maxY ? point.y - r.maxY : 0
            let dx = point.x < r.minX ? r.minX - point.x : point.x > r.maxX ? point.x - r.maxX : 0
            return (i, dy * 3 + dx)
        }
        guard let (i, score) = scored.min(by: { $0.1 < $1.1 }), score < 60 else { return nil }
        let (line, box) = boxed[i]
        let nearby = boxed[max(0, i - 2)...min(boxed.count - 1, i + 2)].map(\.0.text).joined(separator: "\n")

        // The word: the whitespace-delimited token whose box holds the pointer's x.
        var word: String?
        if box.insetBy(dx: -4, dy: -6).contains(point) {
            let s = line.candidate.string
            var best: (String, CGFloat)?
            var idx = s.startIndex
            while idx < s.endIndex {
                while idx < s.endIndex, s[idx].isWhitespace { idx = s.index(after: idx) }
                var end = idx
                while end < s.endIndex, !s[end].isWhitespace { end = s.index(after: end) }
                if idx < end, let b = try? line.candidate.boundingBox(for: idx..<end) {
                    let r = screenRect(b.boundingBox)
                    let d = point.x < r.minX ? r.minX - point.x : point.x > r.maxX ? point.x - r.maxX : 0
                    if best == nil || d < best!.1 { best = (String(s[idx..<end]), d) }
                }
                idx = end
            }
            if let (w, d) = best, d < 8 {
                let trimmed = w.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
                if !trimmed.isEmpty { word = trimmed }
            }
        }
        return Hit(word: word, line: line.text, nearby: nearby)
    }

    /// A Vision box (normalized, bottom-left origin) on screen (top-left coordinates).
    private func screenRect(_ n: CGRect) -> CGRect {
        CGRect(x: area.minX + n.minX * area.width, y: area.minY + (1 - n.maxY) * area.height,
               width: n.width * area.width, height: n.height * area.height)
    }
}
