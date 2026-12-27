import AppKit
import SwiftUI

// Edit mode keeps formatting: the selection is read with its styles, the model edits it with <b>, <i>, <u> and <a href> tags
// on the words, and the result goes back as HTML and RTF next to the plain text, so a rich editor (Google Docs, Pages,
// TextEdit, Notes, Mail…) keeps bold where it was. Only the inline styles travel; the font and size are those of the original.

/// A selection's text with its formatting as tags, and the look of its plain text.
struct RichText: Equatable, @unchecked Sendable {
    /// "Improved it to <b>97%</b>."
    var tagged: String
    var fontName: String?
    var fontFamily: String?
    var fontSize: CGFloat?

    static let tagPattern = try! NSRegularExpression(pattern: #"<(/?)(b|i|u|a)(?:\s+href\s*=\s*"([^"]*)")?\s*>"#, options: .caseInsensitive)

    /// The text without its tags.
    static func plain(_ tagged: String) -> String {
        let ns = tagged as NSString
        return tagPattern.stringByReplacingMatches(in: tagged, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    // MARK: Reading

    /// The formatting of a selection, trimmed of the space at its ends, list bullets left out. Nil without any bold, italic,
    /// underline or link: then the plain text is all there is.
    static func from(_ a: NSAttributedString) -> RichText? {
        let s = NSMutableAttributedString(attributedString: a)
        dropListMarkers(s)
        trim(s)
        guard s.length > 0 else { return nil }
        var styled = false
        var runs: [(text: String, b: Bool, i: Bool, u: Bool, link: String?)] = []
        var longest: (NSFont, Int)?
        s.enumerateAttributes(in: NSRange(location: 0, length: s.length)) { attrs, range, _ in
            let text = (s.string as NSString).substring(with: range)
            let font = attrs[.font] as? NSFont
            let traits = font?.fontDescriptor.symbolicTraits ?? []
            let b = traits.contains(.bold) || (attrs[.ax("AXFontBold")] as? Bool ?? false)
            let i = traits.contains(.italic)
            let u = ((attrs[.underlineStyle] as? Int) ?? 0) != 0
            let link = (attrs[.link] as? URL)?.absoluteString ?? (attrs[.link] as? String)
            if b || i || u || link != nil { styled = true }
            if let font, !b, range.length > (longest?.1 ?? 0) { longest = (font, range.length) }
            runs.append((text, b, i, u, link))
        }
        guard styled else { return nil }
        if longest == nil, let f = s.attribute(.font, at: 0, effectiveRange: nil) as? NSFont { longest = (f, 0) }
        var out = "", open: (b: Bool, i: Bool, u: Bool, link: String?) = (false, false, false, nil)
        func close(from r: (text: String, b: Bool, i: Bool, u: Bool, link: String?)?) {
            // Close in the reverse order they open: <a><b><i><u>.
            if open.u, r?.u != true || r?.link != open.link || r?.b != open.b || r?.i != open.i { out += "</u>"; open.u = false }
            if open.i, r?.i != true || r?.link != open.link || r?.b != open.b { out += "</i>"; open.i = false }
            if open.b, r?.b != true || r?.link != open.link { out += "</b>"; open.b = false }
            if let l = open.link, r?.link != l { out += "</a>"; open.link = nil }
        }
        for r in runs {
            // A line break ends the styles: they open again on the next line.
            for (n, piece) in r.text.components(separatedBy: "\n").enumerated() {
                if n > 0 { close(from: nil); out += "\n" }
                guard !piece.isEmpty else { continue }
                close(from: r)
                if let l = r.link, open.link == nil { out += "<a href=\"\(l.replacingOccurrences(of: "\"", with: "%22"))\">"; open.link = l }
                if r.b, !open.b { out += "<b>"; open.b = true }
                if r.i, !open.i { out += "<i>"; open.i = true }
                if r.u, !open.u { out += "<u>"; open.u = true }
                out += piece
            }
        }
        close(from: nil)
        // Spaces at the edge of a style go outside it ("<b>97% </b>" → "<b>97%</b> "), which models keep better.
        out = out.replacingOccurrences(of: #"(<(?:b|i|u)>)([ \t]+)"#, with: "$2$1", options: .regularExpression)
            .replacingOccurrences(of: #"([ \t]+)(</(?:b|i|u)>)"#, with: "$2$1", options: .regularExpression)
        var rich = RichText(tagged: out)
        if let f = longest?.0 { rich.fontName = f.fontName; rich.fontFamily = f.familyName; rich.fontSize = f.pointSize }
        return rich
    }

    /// The copied formatting, if what was copied is the selection (`plain`), with RTF read first, else HTML.
    static func fromPasteboard(rtf: Data?, html: Data?, plain: String) -> RichText? {
        var a: NSAttributedString?
        if let rtf { a = NSAttributedString(rtf: rtf, documentAttributes: nil) }
        if a == nil, let html {
            // The HTML reader is WebKit's, which wants the main thread.
            let read = { NSAttributedString(html: html, options: [.characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil) }
            a = Thread.isMainThread ? read() : DispatchQueue.main.sync { read() }
        }
        guard let a, let rich = from(a) else { return nil }
        return rich.matches(plain) ? rich : nil
    }

    /// Accessibility's attributed text (native apps: TextEdit, Notes, Pages…) as fonts and links.
    static func fromAccessibility(_ el: AXUIElement, range: CFTypeRef, plain: String) -> RichText? {
        guard let v = AX.param(el, kAXAttributedStringForRangeParameterizedAttribute, range) else { return nil }
        let ax = v as! NSAttributedString
        let out = NSMutableAttributedString(string: ax.string)
        ax.enumerateAttributes(in: NSRange(location: 0, length: ax.length)) { attrs, r, _ in
            if let f = attrs[.ax("AXFont")] as? [String: Any], let name = f["AXFontName"] as? String {
                let size = (f["AXFontSize"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 13
                if let font = NSFont(name: name, size: size) {
                    out.addAttribute(.font, value: font, range: r)
                    let lower = name.lowercased()
                    if ["bold", "black", "heavy", "semibold"].contains(where: lower.contains) { out.addAttribute(.ax("AXFontBold"), value: true, range: r) }
                }
            }
            if let u = attrs[.ax("AXUnderline")] as? NSNumber, u.intValue != 0 { out.addAttribute(.underlineStyle, value: 1, range: r) }
            if let link = attrs[.ax("AXLink")] {
                let el = link as! AXUIElement
                if let url = AX.url(el, kAXURLAttribute) { out.addAttribute(.link, value: url, range: r) }
            }
        }
        guard let rich = from(out) else { return nil }
        return rich.matches(plain) ? rich : nil
    }

    /// Same words as the plain selection? Otherwise the formatting belongs to something else (a list bullet, a stray line).
    func matches(_ plain: String) -> Bool {
        func norm(_ s: String) -> String {
            s.replacingOccurrences(of: "\u{a0}", with: " ").replacingOccurrences(of: "\u{2028}", with: "\n")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmed
        }
        return norm(Self.plain(tagged)) == norm(plain)
    }

    private static func dropListMarkers(_ s: NSMutableAttributedString) {
        // The HTML reader writes "\t•\t" (or "\t1.\t") before each list item.
        let ns = s.string as NSString
        var found: [NSRange] = []
        var at = 0
        while at < ns.length {
            let p = ns.paragraphRange(for: NSRange(location: at, length: 0))
            if let style = s.attribute(.paragraphStyle, at: p.location, effectiveRange: nil) as? NSParagraphStyle, !style.textLists.isEmpty {
                let line = ns.substring(with: p)
                if let m = line.range(of: #"^\t[^\t\n]{1,8}\t"#, options: .regularExpression) {
                    found.append(NSRange(location: p.location, length: (line[m] as Substring).utf16.count))
                }
            }
            at = NSMaxRange(p)
        }
        for r in found.reversed() { s.deleteCharacters(in: r) }
    }

    private static func trim(_ s: NSMutableAttributedString) {
        let ws = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{a0}\u{2028}\u{2029}"))
        while s.length > 0, let c = (s.string as NSString).substring(with: NSRange(location: s.length - 1, length: 1)).unicodeScalars.first, ws.contains(c) {
            s.deleteCharacters(in: NSRange(location: s.length - 1, length: 1))
        }
        while s.length > 0, let c = (s.string as NSString).substring(with: NSRange(location: 0, length: 1)).unicodeScalars.first, ws.contains(c) {
            s.deleteCharacters(in: NSRange(location: 0, length: 1))
        }
    }

    // MARK: Writing

    /// Tagged text as an attributed string in a font: the base font, with bold and italic where tagged.
    static func attributed(_ tagged: String, font: NSFont, color: NSColor? = nil) -> NSAttributedString {
        let out = NSMutableAttributedString()
        walk(tagged) { text, b, i, u, link in
            var f = font
            if b { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
            if i { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            var attrs: [NSAttributedString.Key: Any] = [.font: f]
            if let color { attrs[.foregroundColor] = color }
            if u { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if let link, let url = URL(string: link) { attrs[.link] = url }
            out.append(NSAttributedString(string: text, attributes: attrs))
        }
        return out
    }

    /// For SwiftUI's Text: bold and italic by intent, so they follow its font.
    static func display(_ tagged: String) -> AttributedString {
        var out = AttributedString()
        walk(tagged) { text, b, i, u, link in
            var a = AttributedString(text)
            var intent: InlinePresentationIntent = []
            if b { intent.insert(.stronglyEmphasized) }
            if i { intent.insert(.emphasized) }
            if !intent.isEmpty { a.inlinePresentationIntent = intent }
            if u { a.underlineStyle = .single }
            if let link, let url = URL(string: link) { a.link = url }
            out += a
        }
        return out
    }

    /// The tagged text, by runs.
    static func walk(_ tagged: String, _ run: (String, Bool, Bool, Bool, String?) -> Void) {
        let ns = tagged as NSString
        var b = 0, i = 0, u = 0, links: [String?] = [], at = 0
        func emit(_ upTo: Int) {
            guard upTo > at else { return }
            run(ns.substring(with: NSRange(location: at, length: upTo - at)), b > 0, i > 0, u > 0, links.last ?? nil)
        }
        for m in tagPattern.matches(in: tagged, range: NSRange(location: 0, length: ns.length)) {
            emit(m.range.location)
            at = NSMaxRange(m.range)
            let closing = ns.substring(with: m.range(at: 1)) == "/"
            let d = closing ? -1 : 1
            switch ns.substring(with: m.range(at: 2)).lowercased() {
            case "b": b = max(0, b + d)
            case "i": i = max(0, i + d)
            case "u": u = max(0, u + d)
            default:
                if closing { _ = links.popLast() }
                else { links.append(m.range(at: 3).location == NSNotFound ? nil : ns.substring(with: m.range(at: 3))) }
            }
        }
        emit(ns.length)
    }

    /// HTML for the clipboard, in the original's font. One line stays inline, so it joins the paragraph it's pasted into.
    func html(_ tagged: String) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        var css: [String] = []
        if let fontFamily { css.append("font-family:'\(fontFamily.replacingOccurrences(of: "'", with: ""))'") }
        if let fontSize { css.append("font-size:\(String(format: "%.2f", fontSize))px") }
        let style = css.isEmpty ? "" : " style=\"\(css.joined(separator: ";"))\""
        var lines: [String] = [""]
        Self.walk(tagged) { text, b, i, u, link in
            for (n, piece) in text.components(separatedBy: "\n").enumerated() {
                if n > 0 { lines.append("") }
                guard !piece.isEmpty else { continue }
                var h = esc(piece)
                if u { h = "<u>\(h)</u>" }
                if i { h = "<i>\(h)</i>" }
                if b { h = "<b>\(h)</b>" }
                if let link { h = "<a href=\"\(esc(link).replacingOccurrences(of: "\"", with: "&quot;"))\">\(h)</a>" }
                lines[lines.count - 1] += h
            }
        }
        let body = lines.count == 1 ? "<span\(style)>\(lines[0])</span>"
            : lines.map { "<p style=\"margin:0\"><span\(style)>\($0.isEmpty ? "<br>" : $0)</span></p>" }.joined()
        return "<meta charset=\"utf-8\">" + body
    }

    func rtf(_ tagged: String) -> Data? {
        let font = fontName.flatMap { NSFont(name: $0, size: fontSize ?? 13) } ?? NSFont.systemFont(ofSize: fontSize ?? 13)
        let a = Self.attributed(tagged, font: font)
        return try? a.data(from: NSRange(location: 0, length: a.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    /// What the clipboard gets: rich types next to the plain text.
    func clipboardTypes(_ tagged: String) -> [NSPasteboard.PasteboardType: Data] {
        var d: [NSPasteboard.PasteboardType: Data] = [.html: Data(html(tagged).utf8)]
        if let r = rtf(tagged) { d[.rtf] = r }
        return d
    }

    // MARK: Editing by hand

    /// An editor's text back as tags (any font: only bold, italic, underline and links count).
    static func tagged(from a: NSAttributedString) -> String {
        guard a.length > 0 else { return "" }
        // Lead and trail spaces are kept here; `from` would trim them.
        let lead = a.string.prefix { $0.isWhitespace }, trail = String(a.string.reversed().prefix { $0.isWhitespace }.reversed())
        guard let r = from(a) else { return a.string }
        return lead.count == a.string.count ? a.string : String(lead) + r.tagged + trail
    }
}

extension NSAttributedString.Key {
    static func ax(_ name: String) -> NSAttributedString.Key { NSAttributedString.Key(name) }
}

/// The suggestion with its formatting, to change by hand: ⌘B, ⌘I and ⌘U work on the selected words.
struct RichEditor: NSViewRepresentable {
    enum Style { case bold, italic, underline }

    var tagged: String
    var onChange: (String) -> Void
    static let font = NSFont.systemFont(ofSize: 13.5)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let tv = scroll.documentView as! NSTextView
        tv.drawsBackground = false
        tv.isRichText = true
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 5
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3
        tv.defaultParagraphStyle = para
        tv.typingAttributes = [.font: Self.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
        tv.delegate = context.coordinator
        context.coordinator.set(tagged, in: tv)
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView, tagged != context.coordinator.last else { return }
        context.coordinator.set(tagged, in: tv)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RichEditor
        var last = ""
        init(_ p: RichEditor) { parent = p }

        func set(_ tagged: String, in tv: NSTextView) {
            last = tagged
            let a = NSMutableAttributedString(attributedString: RichText.attributed(tagged, font: RichEditor.font, color: .labelColor))
            if let para = tv.defaultParagraphStyle { a.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: a.length)) }
            tv.textStorage?.setAttributedString(a)
        }

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView, let storage = tv.textStorage else { return }
            last = RichText.tagged(from: storage)
            parent.onChange(last)
        }
    }

    /// Turns a style on for the selected words, or off where they all have it already.
    @MainActor static func toggle(_ style: Style, in tv: NSTextView) {
        guard let storage = tv.textStorage else { return }
        let r = tv.selectedRange()
        func has(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
            switch style {
            case .bold: return (attrs[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) ?? false
            case .italic: return (attrs[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.italic) ?? false
            case .underline: return ((attrs[.underlineStyle] as? Int) ?? 0) != 0
            }
        }
        let fm = NSFontManager.shared
        func change(_ attrs: inout [NSAttributedString.Key: Any], on: Bool) {
            switch style {
            case .underline: attrs[.underlineStyle] = on ? NSUnderlineStyle.single.rawValue : 0
            case .bold, .italic:
                let f = attrs[.font] as? NSFont ?? font
                let trait: NSFontTraitMask = style == .bold ? .boldFontMask : .italicFontMask
                attrs[.font] = on ? fm.convert(f, toHaveTrait: trait) : fm.convert(f, toNotHaveTrait: trait)
            }
        }
        guard r.length > 0 else {   // nothing selected: what's typed next
            var attrs = tv.typingAttributes
            change(&attrs, on: !has(attrs))
            tv.typingAttributes = attrs
            return
        }
        var all = true
        storage.enumerateAttributes(in: r) { attrs, _, _ in if !has(attrs) { all = false } }
        guard tv.shouldChangeText(in: r, replacementString: nil) else { return }
        storage.beginEditing()
        storage.enumerateAttributes(in: r) { attrs, sub, _ in
            var a = attrs
            change(&a, on: !all)
            storage.setAttributes(a, range: sub)
        }
        storage.endEditing()
        tv.didChangeText()
    }
}
