import AppKit

/// Where a source page should open: the words the answer linked, the sentence they were in, and the text the model
/// read from that page (Claude's cited text, or the snippet a local model's search returned). The preview scrolls to
/// the best match and highlights it until the page is closed.
struct PageFocus: Equatable {
    var label = ""
    var sentence = ""
    var quotes: [String] = []

    var isEmpty: Bool { label.trimmed.isEmpty && sentence.trimmed.isEmpty && quotes.allSatisfy { $0.trimmed.isEmpty } }

    /// The sentence of `text` that holds the characters at `range` (plain text, as the card shows it).
    static func sentence(in text: String, around range: NSRange) -> String {
        let ns = text as NSString
        guard range.location != NSNotFound, range.location <= ns.length else { return "" }
        let ends = CharacterSet(charactersIn: ".!?\n")
        var start = range.location
        while start > 0 {
            let c = ns.substring(with: NSRange(location: start - 1, length: 1))
            // "2014." in "from 2014 to 2019." isn't a stop; a stop is one followed by a space.
            if c.unicodeScalars.allSatisfy(ends.contains), start < ns.length,
               ns.substring(with: NSRange(location: start, length: 1)) == " " || c == "\n" { break }
            start -= 1
        }
        var end = min(ns.length, range.location + range.length)
        while end < ns.length {
            let c = ns.substring(with: NSRange(location: end, length: 1))
            end += 1
            if c.unicodeScalars.allSatisfy(ends.contains),
               end >= ns.length || ns.substring(with: NSRange(location: end, length: 1)) == " " { break }
        }
        return ns.substring(with: NSRange(location: start, length: end - start)).trimmed
    }

    /// The script that finds the passage and highlights it. It keeps trying for a while, since pages like Reddit build
    /// their text after the load finishes. Runs once per page.
    var script: String {
        let spec: [String: Any] = ["label": label, "sentence": sentence, "quotes": quotes.map { String($0.prefix(1500)) }]
        let json = (try? JSONSerialization.data(withJSONObject: spec)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "(\(Self.finder))(\(json));"
    }

    /// Plain JavaScript, so the same code runs in the preview and in the test page.
    static let finder = #"""
    function (spec) {
      if (window.__acchaFocus) return 'again';
      window.__acchaFocus = 'looking';
      const STOP = new Set('a an the and or of to in on at by for with from as is was were be been are it its his her their this that these those he she they we you i not but has have had do did so than then there which who whom what when where how also into over about after before more most very can could would should will may might just one'.split(' '));
      const isWord = c => /[\p{L}\p{N}]/u.test(c);
      const norm = s => { let o = '', sp = true; for (const ch of String(s).toLowerCase()) { if (isWord(ch)) { o += ch; sp = false } else if (!sp) { o += ' '; sp = true } } return o.trim() };
      const tokens = s => norm(s).split(' ').filter(w => w && !STOP.has(w));
      const BLOCK = 'p,li,td,th,dd,dt,blockquote,pre,figcaption,h1,h2,h3,h4,h5,h6,[slot="comment"],[slot="text-body"]';

      // All visible text, lower-cased with runs of non-letters as one space, mapped back to its nodes.
      function flatten() {
        const map = []; let flat = '', sp = true;
        const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, { acceptNode(n) {
          const p = n.parentElement;
          if (!p || !n.data.trim()) return NodeFilter.FILTER_REJECT;
          if (p.closest('script,style,noscript,template,head,svg')) return NodeFilter.FILTER_REJECT;
          return NodeFilter.FILTER_ACCEPT } });
        let n;
        while ((n = walk.nextNode())) {
          const d = n.data;
          for (let i = 0; i < d.length; i++) {
            const ch = d[i].toLowerCase();
            if (isWord(ch)) { flat += ch; map.push([n, i]); sp = false }
            else if (!sp) { flat += ' '; map.push([n, i]); sp = true }
          }
          if (!sp) { flat += ' '; map.push([n, d.length]); sp = true }
        }
        return { flat, map };
      }
      function rangeOf(f, at, len) {
        const a = f.map[at], b = f.map[Math.min(at + len, f.map.length) - 1];
        if (!a || !b) return null;
        const r = document.createRange();
        try { r.setStart(a[0], a[1]); r.setEnd(b[0], Math.min(b[1] + 1, b[0].data.length)); } catch (e) { return null }
        return r;
      }
      function visible(r) {
        const rects = r.getClientRects();
        for (const x of rects) if (x.width > 0 && x.height > 0) return true;
        return false;
      }
      // How much of the answer's claim a block of the page holds: the linked words count double, numbers triple,
      // and a number in the linked words that isn't there rules the block out.
      const want = new Map();
      for (const w of tokens(spec.sentence)) want.set(w, /\d/.test(w) ? 3 : 1);
      for (const w of tokens(spec.label)) want.set(w, /\d/.test(w) ? 4 : 2);
      const labelNumbers = tokens(spec.label).filter(w => /\d/.test(w));
      const total = [...want.values()].reduce((a, b) => a + b, 0);
      function score(text) {
        if (!total) return 0;
        const have = new Set(norm(text).split(' '));
        if (labelNumbers.some(n => !have.has(n))) return 0;
        let s = 0;
        for (const [w, v] of want) if (have.has(w)) s += v;
        return s / total;
      }
      function blockOf(r) {
        let el = r.startContainer.parentElement;
        return (el && el.closest(BLOCK)) || el;
      }
      // Pieces of what the model read: whole, then each sentence or part between "…", longest first.
      function pieces(q) {
        const out = [norm(q)];
        for (const part of String(q).split(/\.\.\.|…|(?<=[.!?])\s+|\n+/)) {
          const p = norm(part);
          if (p.split(' ').length >= 4) out.push(p);
        }
        return [...new Set(out)].filter(p => p.length >= 12).sort((a, b) => b.length - a.length).slice(0, 12);
      }
      function find() {
        const f = flatten();
        let best = null;
        const consider = (r, s, how) => { if (r && visible(r) && (!best || s > best.s)) best = { r, s, how } };
        // Text the model read, word for word.
        for (const q of spec.quotes || []) for (const p of pieces(q)) {
          let at = f.flat.indexOf(p), seen = 0;
          while (at >= 0 && seen++ < 5) {
            const r = rangeOf(f, at, p.length);
            if (r) consider(r, (total ? 0.35 + score(blockOf(r)?.innerText || p) : 0.6) + Math.min(p.length, 300) / 3000, 'quote');
            at = f.flat.indexOf(p, at + 1);
          }
        }
        // The linked words themselves.
        const lw = norm(spec.label);
        if (lw.split(' ').length >= 2 || /\d/.test(lw)) {
          let at = f.flat.indexOf(lw), seen = 0;
          while (at >= 0 && seen++ < 8) {
            const r = rangeOf(f, at, lw.length);
            if (r) consider(r, 0.3 + score(blockOf(r)?.innerText || lw), 'words');
            at = f.flat.indexOf(lw, at + 1);
          }
        }
        // A paragraph that says the same thing in other words ("highest ranking was 74").
        const blocks = new Set();
        for (const el of document.querySelectorAll(BLOCK)) blocks.add(el);
        if (total) for (const el of blocks) {
          const t = el.innerText || '';
          if (t.length < 8 || t.length > 4000) continue;
          const s = score(t);
          if (s < 0.45) continue;
          if (best && s <= best.s) continue;
          const r = document.createRange();
          r.selectNodeContents(el);
          consider(narrow(el) || r, s, 'similar');
        }
        return best;
      }
      // Inside a matching paragraph, the stretch from the first to the last linked word, when that's short.
      function narrow(el) {
        const words = tokens(spec.label);
        if (!words.length) return null;
        const f = { flat: '', map: [] };
        const walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
        let n, sp = true;
        while ((n = walk.nextNode())) for (let i = 0; i <= n.data.length; i++) {
          const ch = i < n.data.length ? n.data[i].toLowerCase() : ' ';
          if (isWord(ch)) { f.flat += ch; f.map.push([n, i]); sp = false } else if (!sp) { f.flat += ' '; f.map.push([n, i]); sp = true }
        }
        const hits = [];
        for (const w of words) { const m = new RegExp('(^| )' + w.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '( |$)').exec(f.flat); if (m) hits.push([m.index + m[1].length, w.length]) }
        if (hits.length < Math.min(2, words.length)) return null;
        const from = Math.min(...hits.map(h => h[0])), to = Math.max(...hits.map(h => h[0] + h[1]));
        if (to - from > 160) return null;
        return rangeOf(f, from, to - from);
      }
      // Marks the passage and keeps it marked: bright at first, then a little softer so the words read easily. The marks
      // lie over the page rather than in it, so they're put back in place whenever the page moves its text.
      function mark(r) {
        const el = r.startContainer.nodeType === 1 ? r.startContainer : r.startContainer.parentElement;
        el.scrollIntoView({ block: 'center', inline: 'nearest' });
        const root = document.documentElement;
        let marks = [], was = '', soft = false, due = false;
        const place = () => {
          due = false;
          const at = [...r.getClientRects()].filter(x => x.width >= 1 && x.height >= 1)
            .map(x => [x.left + scrollX - 1, x.top + scrollY, x.width + 2, x.height]);
          const now = at.map(x => x.map(Math.round)).join(';');
          if (now === was && marks.every(m => m.isConnected)) return;
          was = now;
          marks.forEach(m => m.remove());
          marks = at.map(([x, y, w, h]) => {
            const m = document.createElement('div');
            m.setAttribute('data-accha-mark', '');
            m.style.cssText = 'position:absolute;pointer-events:none;z-index:2147483647;border-radius:4px;' +
              'background:rgba(255,196,0,.42);box-shadow:0 0 0 2px rgba(255,196,0,.42);transition:opacity .7s ease;' +
              `opacity:${soft ? .7 : 1};left:${x}px;top:${y}px;width:${w}px;height:${h}px`;
            root.appendChild(m);
            return m;
          });
        };
        const later = () => { if (!due) { due = true; setTimeout(place, 16) } };
        setTimeout(() => {
          place();
          addEventListener('resize', later);
          addEventListener('scroll', later, { capture: true, passive: true });   // text in a box that scrolls by itself
          new ResizeObserver(later).observe(document.body);
          setInterval(later, 1000);                                             // anything else that shifts the text
          setTimeout(() => { soft = true; marks.forEach(m => m.style.opacity = '.7') }, 1500);
        }, 120);
      }
      let tries = 0, last = null;
      return new Promise(done => {
        (function attempt() {
          tries++;
          const hit = find();
          // A word-for-word hit is taken at once; a looser one only once the page has stopped changing.
          const sure = hit && (hit.how !== 'similar' || (last && last.how === 'similar' && last.s === hit.s) || tries >= 6);
          if (sure && hit.s >= 0.45) { window.__acchaFocus = hit.how; mark(hit.r); done(hit.how + ' ' + hit.s.toFixed(2) + '|' + hit.r.toString().replace(/\s+/g, ' ').trim().slice(0, 200)); return }
          last = hit;
          if (tries >= 16) { window.__acchaFocus = 'none'; done('none'); return }
          setTimeout(attempt, 600);
        })();
      });
    }
    """#
}

/// `ContextLens --focus-test`: opens made-up pages in real previews (offscreen, nothing saved) and checks each scrolls
/// to the right passage. The unit-test runner can't load pages, so this runs in the app's own binary.
@MainActor
enum FocusCheck {
    struct Case {
        let name: String
        let html: String
        let focus: PageFocus
        /// Words the found passage must hold; nil when nothing should be found.
        let expect: String?
    }

    static let filler = (1...40).map { "<p>Filler paragraph \($0) about cue sports, tables and chalk, with nothing to see.</p>" }.joined()

    static let cases: [Case] = [
        Case(name: "quote word for word",
             html: "<h1>Pankaj Advani</h1>\(filler)<p>He won the IBSF World Billiards Championship every year from 2014 to 2019, a record run.</p>\(filler)",
             focus: PageFocus(label: "every year", sentence: "He won the IBSF Billiards Championship every year from 2014 to 2019.",
                              quotes: ["He won the IBSF World Billiards Championship every year from 2014 to 2019"]),
             expect: "every year from 2014 to 2019"),
        Case(name: "same claim in other words (a Reddit comment)",
             html: "<h1>Is he the greatest?</h1>\(filler)<shreddit-comment><div slot=\"comment\"><p>Problem is the competition he faced. And most of his titles are amateur championships, his record in the professional snooker scene is average - his highest ranking was 74.</p></div></shreddit-comment>\(filler)<p>Ranked 108 in another list.</p>",
             focus: PageFocus(label: "highest ranking of 74", sentence: "His professional snooker career has been more modest, with a highest ranking of 74.",
                              quotes: ["Is Pankaj Advani the greatest ever Indian sportsperson? r/india"]),
             expect: "highest ranking was 74"),
        Case(name: "text that arrives after the load",
             html: "<h1>Thread</h1>\(filler)<div id=late></div><script>setTimeout(()=>{document.getElementById('late').innerHTML='<p>The final was played in Doha in 2023 before a full hall.</p>'},2500)</script>",
             focus: PageFocus(label: "Doha in 2023", sentence: "The final was in Doha in 2023.", quotes: []),
             expect: "Doha in 2023"),
        Case(name: "a snippet with gaps",
             html: "<h1>Museum</h1>\(filler)<p>The museum opened in 1929 on Fifth Avenue.</p>\(filler)<p>Its collection holds nearly 200,000 works of modern art.</p>",
             focus: PageFocus(label: "200,000 works", sentence: "It holds about 200,000 works.",
                              quotes: ["Founded in 1929 … Its collection holds nearly 200,000 works of modern art. Open daily"]),
             expect: "200 000 works"),
        Case(name: "nothing like it on the page",
             html: "<h1>Recipes</h1>\(filler)",
             focus: PageFocus(label: "highest ranking of 74", sentence: "He reached a highest ranking of 74.", quotes: []),
             expect: nil),
    ]

    static func runIfAsked() {
        guard CommandLine.arguments.contains("--focus-test") else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("accha-focus-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var failed = 0
            for (i, c) in cases.enumerated() {
                let file = dir.appendingPathComponent("\(i).html")
                try? "<!doctype html><meta charset=utf-8><body style='font:16px sans-serif'>\(c.html)</body>".write(to: file, atomically: true, encoding: .utf8)
                let web = WebCard(url: file, title: c.name, owner: nil, size: NSSize(width: 560, height: 680),
                                  dataStore: .nonPersistent(), focus: c.focus, onClose: { _ in })
                web.panel.setFrameOrigin(NSPoint(x: -4000, y: -4000))
                let end = Date().addingTimeInterval(20)
                while web.focusResult == nil, Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
                let r = web.focusResult ?? "timeout"
                let found = r.components(separatedBy: "|").dropFirst().joined(separator: "|")
                let norm = { (s: String) in s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") }
                let ok = c.expect.map { norm(found).contains(norm($0)) } ?? r.hasPrefix("none")
                if !ok { failed += 1 }
                if i == 0 {
                    // Still there once it used to have faded, and still on its words after the preview changes width.
                    try? await Task.sleep(for: .seconds(3))
                    web.panel.setContentSize(NSSize(width: 400, height: 680))
                    try? await Task.sleep(for: .milliseconds(1500))
                    let spot = await web.run("""
                    const m = [...document.querySelectorAll('[data-accha-mark]')].map(e => e.getBoundingClientRect());
                    const p = [...document.querySelectorAll('p')].find(e => e.textContent.includes('IBSF')).getBoundingClientRect();
                    return [innerWidth, JSON.stringify(m.map(x => [x.left, x.top, x.right, x.bottom].map(Math.round))), JSON.stringify([p.left, p.top, p.right, p.bottom].map(Math.round)), m.length > 1 && m.every(x => x.top >= p.top - 2 && x.bottom <= p.bottom + 2 && x.left >= p.left - 4 && x.right <= p.right + 4)].join(' ');
                    """) as? String ?? "no answer"
                    let stays = spot.hasPrefix("400 ") && spot.hasSuffix("true")
                    if !stays { failed += 1 }
                    print(stays ? "ok  " : "FAIL", "highlight stays, and follows its words →", spot)
                }
                print(ok ? "ok  " : "FAIL", c.name, "→", r)
                if let at = CommandLine.arguments.firstIndex(of: "--focus-test"), at + 1 < CommandLine.arguments.count {
                    try? await Task.sleep(for: .milliseconds(400))   // the highlight is on by now
                    if let img = await web.snapshot(), let tiff = img.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[at + 1]).appendingPathComponent("focus-\(i).png"))
                    }
                }
                web.panel.close()
            }
            try? FileManager.default.removeItem(at: dir)
            print(failed == 0 ? "all \(cases.count) passed" : "\(failed) of \(cases.count) failed")
            exit(failed == 0 ? 0 : 1)
        }
        app.run()
    }
}
