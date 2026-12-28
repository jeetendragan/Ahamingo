import AppKit
import SwiftUI

// MARK: - Entity kind (drives the card's accent)

/// What the card is about, read from its `_type · identity_` line. Gives the card its accent colour and glyph.
struct EntityKind: Equatable {
    let label: String
    let symbol: String
    let color: Color

    /// Before the kind is known, and for kinds without their own colour: the persona's colour.
    static var generic: EntityKind { EntityKind(label: "", symbol: "sparkle", color: PersonaStore.active.color) }

    private static let personSymbol = "person.fill", investorSymbol = "chart.line.uptrend.xyaxis"
    /// What models write for a person instead of "Person". Whole words, so "executive" isn't found inside another.
    private static let roles: Set<String> = [
        "executive", "cfo", "cto", "coo", "cofounder", "entrepreneur", "businessman", "businesswoman", "businessperson", "president", "chairman",
        "chairwoman", "minister", "senator", "governor", "mayor", "king", "queen", "scientist", "researcher", "professor", "engineer", "physicist",
        "mathematician", "economist", "philosopher", "historian", "writer", "novelist", "poet", "director", "filmmaker", "actress", "comedian",
        "musician", "singer", "rapper", "composer", "painter", "designer", "architect", "lawyer", "judge", "activist", "athlete", "footballer",
        "cricketer", "coach", "podcaster", "youtuber", "influencer", "streamer", "celebrity", "astronaut", "chef",
    ]

    var isPerson: Bool { symbol == Self.personSymbol }
    var isInvestor: Bool { symbol == Self.investorSymbol }
    /// Restaurants, venues and places get a map and pictures (Places.swift).
    var isPlace: Bool { symbol == "fork.knife" || symbol == "mappin.and.ellipse" }

    static func from(type raw: String) -> EntityKind {
        let t = raw.lowercased()
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        let label = raw.trimmingCharacters(in: .whitespaces)
        if has("investor", "venture", "fund", "vc ", "angel") {
            return .init(label: label, symbol: investorSymbol, color: Color(red: 0.13, green: 0.66, blue: 0.43))
        }
        if has("person", "people", "founder", "ceo", "politician", "author", "artist", "athlete", "actor", "journalist")
            || !Set(t.components(separatedBy: CharacterSet.letters.inverted)).isDisjoint(with: roles) && !has("order", "agreement", "role", "title") {
            return .init(label: label, symbol: personSymbol, color: Color(red: 0.31, green: 0.45, blue: 0.98))
        }
        if has("company", "startup", "org", "agency", "institution", "university", "brand", "bank", "nonprofit") {
            return .init(label: label, symbol: "building.2.fill", color: Color(red: 0.05, green: 0.62, blue: 0.70))
        }
        if has("restaurant", "café", "cafe", "bar", "shop", "venue", "hotel", "food") {
            return .init(label: label, symbol: "fork.knife", color: Color(red: 0.96, green: 0.50, blue: 0.16))
        }
        if has("place", "city", "country", "region", "neighbourhood", "neighborhood", "location", "museum", "gallery", "park", "landmark",
               "attraction", "monument", "theatre", "theater", "stadium", "arena", "address", "beach", "temple", "church", "palace", "castle") {
            return .init(label: label, symbol: "mappin.and.ellipse", color: Color(red: 0.92, green: 0.33, blue: 0.30))
        }
        if has("product", "app", "software", "device", "chip", "model", "repo", "library", "tool") {
            return .init(label: label, symbol: "shippingbox.fill", color: Color(red: 0.62, green: 0.36, blue: 0.95))
        }
        if has("event", "conference", "election", "launch") {
            return .init(label: label, symbol: "calendar", color: Color(red: 0.90, green: 0.30, blue: 0.48))
        }
        if has("paper", "book", "film", "movie", "show", "album", "song", "article", "work") {
            return .init(label: label, symbol: "book.closed.fill", color: Color(red: 0.75, green: 0.52, blue: 0.24))
        }
        if has("term", "concept", "acronym", "jargon", "definition", "idea", "law", "protocol") {
            return .init(label: label, symbol: "text.book.closed.fill", color: Color(red: 0.85, green: 0.35, blue: 0.75))
        }
        return .init(label: label, symbol: EntityKind.generic.symbol, color: EntityKind.generic.color)
    }
}

/// The card's Markdown, split into the parts the layout gives their own look.
struct CardContent {
    var title: String?
    var kind: EntityKind?
    var identity: String?
    var body: [String] = []      // everything else, line by line

    init(_ markdown: String) {
        var lines = markdown.components(separatedBy: "\n")
        // `# Name`
        if let i = lines.firstIndex(where: { !$0.trimmed.isEmpty }), lines[i].trimmed.hasPrefix("# ") {
            title = String(lines[i].trimmed.dropFirst(2))
            lines.remove(at: i)
            // `_type · identity_` right after it
            if let j = lines.firstIndex(where: { !$0.trimmed.isEmpty }) {
                let l = lines[j].trimmed
                if l.hasPrefix("_"), l.count > 1 {
                    let parts = Self.typeLine(l)
                    kind = EntityKind.from(type: parts[0])
                    identity = parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : nil
                    lines.remove(at: j)
                }
            }
        }
        body = lines
    }

    /// `_type · identity_` split into its parts. Tolerates a model that copies the format's
    /// placeholder brackets ("<concept>") or puts a full stop after the closing underscore.
    static func typeLine(_ line: String) -> [String] {
        line.replacingOccurrences(of: #"[_*>]+\.?\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_* "))
            .components(separatedBy: " · ")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "<>_* ")) }
    }
}

// MARK: - Glass

/// The card's background: frosted glass, a neutral tint over it whose strength is the "Card background" setting
/// (defaults `cardSolidity`, 0 = glass, 1 = solid), a small corner wash of the entity's colour kept out of the text, and a gloss.
struct CardBackdrop: View {
    let accent: Color
    /// Blur what's drawn inside our own window (the Settings preview) rather than what's behind it.
    var inWindow = false
    /// A fixed strength for previews; nil follows the setting.
    var fixed: Double?
    @AppStorage("cardSolidity") private var setting = CardBackdrop.defaultSolidity
    private var solidity: Double { fixed ?? setting }
    @Environment(\.colorScheme) private var scheme
    static let defaultSolidity = 0.85

    var body: some View {
        ZStack(alignment: .topLeading) {
            if inWindow { Rectangle().fill(.ultraThinMaterial) } else { GlassBackground() }
            Color(white: scheme == .dark ? 0.11 : 0.98).opacity(solidity)
            // Colour only around the header's badge, fading out before the text starts.
            RadialGradient(colors: [accent.opacity(scheme == .dark ? 0.22 : 0.12), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 160)
            LinearGradient(colors: [Color.white.opacity(scheme == .dark ? 0.05 : 0.35), .clear],
                           startPoint: .top, endPoint: .center)
        }
    }
}

/// Native frosted material behind the card. Stays "active" even though the panel never becomes main.
struct GlassBackground: NSViewRepresentable {
    /// Offscreen renders can't see behind the window: blend within it instead.
    static var withinWindow = false
    var material: NSVisualEffectView.Material = .popover

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = Self.withinWindow ? .withinWindow : .behindWindow
        v.state = .active
        v.isEmphasized = true
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

// MARK: - Card

struct LensView: View {
    @ObservedObject var vm: LensViewModel
    var onClose: () -> Void
    var onDrag: () -> Void = {}
    var onSize: (CardSize) -> Void = { _ in }
    var onChats: () -> Void = {}
    var onPreview: (URL, String) -> Void = { _, _ in }
    /// Filling the middle of the app's main window: no card around it, and no size, settings or close buttons.
    var inWindow = false
    @State private var appeared = false
    @AppStorage("cardZoom") private var storedZoom = 1.0
    private var zoom: CGFloat { CGFloat(Zoom.clamp(storedZoom)) * vm.size.textScale }
    @State private var width: CGFloat = 0
    /// Almost full: the conversation in a column of its own, with pictures, map and sources beside it once there's room.
    private var column: CGFloat { vm.size == .full ? 760 : .infinity }
    private var railPlace: PlaceInfo? {
        guard let place = vm.place, let turn = vm.turns.first, place.name == Places.subject(of: CardContent(vm.shown(turn)))?.name else { return nil }
        return place
    }
    static let besideWidth: CGFloat = 256
    /// Previous chats in a column of their own.
    private var beside: Bool { vm.size == .full && vm.chatsBeside && width >= 800 }

    /// Previous chats over a small or medium card, under the button that opened them.
    private var chatsOver: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack(alignment: .topLeading) {
            Color.black.opacity(scheme == .dark ? 0.35 : 0.12).contentShape(Rectangle()).onTapGesture(perform: onChats)
            ChatList(vm: vm.chats, accent: accent.color, current: vm.savedID)
                .padding(8)
                .frame(maxWidth: 400, maxHeight: 440)
                .background(shape.fill(Color(white: scheme == .dark ? 0.15 : 0.99)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
                .padding(.horizontal, 10).padding(.bottom, 14)
        }
        .transition(.opacity)
    }
    private var hasRail: Bool { vm.size == .full && width - (beside ? Self.besideWidth : 0) >= 900 && (railPlace != nil || !vm.sources.isEmpty) }
    @State private var copied = false
    @ObservedObject private var speech = PersonaVoice.shared
    @Environment(\.colorScheme) private var scheme

    static let radius: CGFloat = 16

    private var accent: EntityKind {
        vm.turns.first.flatMap { CardContent($0.markdown).kind } ?? .generic
    }

    var body: some View {
        Group { if inWindow { page } else { card } }
        .environment(\.cardZoom, zoom)
        .environment(\.linkPicked, LinkPicked { url, label, sentence in vm.pickedLink = (url, label, sentence, Date()) })
        .environment(\.openURL, OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .systemAction }
            vm.signals.sourcesOpened += 1
            onPreview(url, url.host ?? url.absoluteString)
            return .handled
        })
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) { conversation }
                if hasRail { rail.transition(.opacity) }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(.easeOut(duration: 0.3), value: vm.sources.isEmpty)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            HStack(spacing: 0) {
                if beside {
                    ChatList(vm: vm.chats, accent: accent.color, current: vm.savedID, narrow: true, focus: false)
                        .padding(.horizontal, 12).padding(.top, 4)
                        .frame(width: Self.besideWidth)
                        .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.09)).frame(width: 1) }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                VStack(alignment: .leading, spacing: 0) { conversation }
                if hasRail { rail.transition(.opacity) }
            }
            .overlay(alignment: .topLeading) { if vm.chatsOpen, vm.size != .full { chatsOver } }
            .animation(.easeOut(duration: Motion.reduced ? 0 : 0.2), value: beside)
            .animation(.easeOut(duration: Motion.reduced ? 0 : 0.15), value: vm.chatsOpen)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .frame(minWidth: 320, minHeight: 240)
        .background { cardBackground }
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .overlay {
            // Hairline edge: a light rim on top, fading down, like machined glass.
            RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.22 : 0.85),
                                                      .white.opacity(scheme == .dark ? 0.06 : 0.25)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
            RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                .strokeBorder(Color.black.opacity(scheme == .dark ? 0.5 : 0.10), lineWidth: 0.5)
        }
        .scaleEffect(appeared ? 1 : appear.scale, anchor: .top)
        .offset(y: appeared ? 0 : appear.offset)
        .opacity(appeared ? 1 : 0)
        .animation(appear.animation, value: appeared)
        .animation(.easeOut(duration: 0.3), value: vm.sources.isEmpty)
        .animation(.easeInOut(duration: 0.4), value: accent)
        .onAppear { appeared = true }
    }

    /// The turns, and under them the sources, suggestions and the question box.
    @ViewBuilder private var conversation: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(vm.turns.enumerated()), id: \.element.id) { index, turn in
                        if let q = turn.question {
                            question(q)
                            if index == 0, !inWindow, vm.turns.count == 1, let scope = vm.scope {
                                ScopeLine(scope: scope, working: vm.isWorking, accent: accent.color, zoom: zoom) { vm.switchScope() }
                            }
                        }
                        if let note = vm.searchNote(turn), !turn.markdown.trimmed.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                                Text(note).fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(size: 11.5 * zoom, weight: .medium))
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.14)))
                            .accessibilityElement(children: .combine)
                        }
                        if index == 0, vm.mode == .ask, vm.choosing {
                            if vm.askShortcut { SnipMenuView(vm: vm, accent: accent.color) } else { AskStart(vm: vm, accent: accent.color) }
                        } else if turn.markdown.trimmed.isEmpty && vm.isWorking && turn.id == vm.turns.last?.id {
                            LoadingSkeleton(status: vm.status, accent: accent.color, compact: index > 0 || turn.question != nil)
                        } else if index == 0, turn.question == nil {
                            CardMarkdown(content: CardContent(vm.shown(turn)), accent: accent, photo: vm.photo, place: hasRail ? nil : vm.place)
                        } else {
                            CardMarkdown(content: CardContent(vm.shown(turn)), accent: accent, isFollowUp: true)
                        }
                    }
                    if let error = vm.error { errorBox(error) }

                }
                .padding(.horizontal, 18)
                .padding(.top, 4)
                .padding(.bottom, 16)
                .frame(maxWidth: column, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(.easeOut(duration: 0.25), value: vm.turns.count)
                // A follow-up answer stays in view as it streams. The first answer is read from the top.
                .background(FollowScroll(active: vm.isWorking && vm.turns.count > 1, run: vm.turns.count))
            }
            .scrollIndicators(.never)
            VStack(alignment: .leading, spacing: 0) {
                if !vm.sources.isEmpty, !hasRail {
                    sourcesRow
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if vm.choosing, vm.mode == .ask, vm.menu.isEmpty, !(vm.askShortcut && vm.isReading) { AskHints() }
                if vm.feedbackOpen {
                    FeedbackBox(vm: vm, accent: accent.color, zoom: zoom).transition(.opacity)
                } else if vm.noteSaved {
                    Label("Feedback saved", systemImage: "checkmark")
                        .font(.system(size: 11.5 * zoom, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 18).padding(.vertical, 5).transition(.opacity)
                } else if !vm.suggestions.isEmpty, !vm.isWorking, vm.draft.isEmpty, !vm.voice.isBusy {
                    FollowUpSuggestions(vm: vm, accent: accent.color)
                        .transition(.opacity)
                }
                if vm.choosing, !vm.askShortcut { ModeChips(vm: vm, accent: accent.color) }
                followUpField
            }
            .frame(maxWidth: column)
            .frame(maxWidth: .infinity)
    }

    /// Beside the conversation in an almost-full card.
    private var rail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let railPlace { PlaceView(place: railPlace, accent: accent.color, inRail: true) }
                if !vm.sources.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        RailTitle("Sources")
                        ForEach(vm.sources) { s in
                            if let url = URL(string: s.url) {
                                VStack(alignment: .leading, spacing: 3) {
                                    sourceChip(s, url)
                                    if !s.title.isEmpty, s.title != s.domain {
                                        Text(s.title).font(.system(size: 12 * zoom / vm.size.textScale)).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 5)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 22).padding(.top, 6).padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .frame(width: 400)
        .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.09)).frame(width: 1) }
    }

    private var appear: (scale: CGFloat, offset: CGFloat, animation: Animation) { Motion.appear() }

    private var cardBackground: some View {
        CardBackdrop(accent: accent.color)
    }

    // MARK: Header (the drag handle)

    private var header: some View {
        HStack(spacing: 8) {
            let open = vm.size == .full ? vm.chatsBeside : vm.chatsOpen
            if !inWindow { HeaderButton(symbol: vm.size == .full ? "sidebar.left" : "clock.arrow.circlepath", help: (open ? "Hide" : "Show") + " previous chats (⌘Y)", action: onChats) }
            Text(vm.contextSummary)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(maxHeight: .infinity)
                .background { if !inWindow { DoubleClickArea { onSize(vm.size == .small ? .medium : .small) } } }
            if vm.isWorking, !(vm.mode == .ask && vm.choosing) {
                ProgressView().controlSize(.mini).transition(.opacity)
            }
            if let last = vm.turns.last?.markdown, !last.trimmed.isEmpty, !vm.isWorking {
                let reading = speech.speaking == last
                HeaderButton(symbol: reading ? "stop.fill" : "speaker.wave.2", help: reading ? "Stop reading" : "Read aloud") {
                    if reading { speech.stop() } else { speech.speak(last); vm.signals.readAloud += 1 }
                }
                .transition(.opacity)
                if vm.canRate {
                    HeaderButton(symbol: vm.rating == .up ? "hand.thumbsup.fill" : "hand.thumbsup", help: "Good answer") { vm.rate(.up) }
                        .transition(.opacity)
                    HeaderButton(symbol: vm.rating == .down ? "hand.thumbsdown.fill" : "hand.thumbsdown", help: "Bad answer") {
                        vm.rate(.down)
                    }
                    .transition(.opacity)
                }
            }
            HeaderButton(symbol: copied ? "checkmark" : "square.on.square", help: "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(SourceLinks.plain(vm.copyText), forType: .string)
                vm.signals.copies += 1
                withAnimation(.easeOut(duration: 0.15)) { copied = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation { copied = false } }
            }
            if !inWindow {
                CardSizeControl(size: vm.size, accent: accent.color, pick: onSize)
                HeaderButton(symbol: "gearshape", help: "Settings", action: OpenSettings.now)
                HeaderButton(symbol: "xmark", help: "Close (Esc)", action: onClose)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, inWindow ? 44 : 10)
        .padding(.trailing, inWindow ? 16 : 10)
        .padding(.top, inWindow ? 5 : 11)
        .padding(.bottom, 9)
        .background { if !inWindow { WindowDragArea(onDrag: onDrag).help("Drag to move") } }
        .animation(.easeOut(duration: 0.2), value: vm.isWorking)
    }

    private func question(_ q: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 10 * zoom, weight: .semibold))
                .foregroundStyle(accent.color)
            Text(q)
                .font(.system(size: 12.5 * zoom, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.05)))
        .padding(.top, 4)
    }

    private func errorBox(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.system(size: 12.5 * zoom)).foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.25), lineWidth: 0.5))
    }

    // MARK: Sources

    private var sourcesRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Hairline()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("Sources")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 2)
                    ForEach(vm.sources) { s in
                        if let url = URL(string: s.url) {
                            sourceChip(s, url)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 4)
            }
        }
        .padding(.bottom, 4)
    }

    private func sourceChip(_ s: Source, _ url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 5) {
                Text(String(s.domain.prefix(1)).uppercased())
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(SourceTint.color(for: s.domain).gradient))
                Text(s.domain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.8))
            }
            .padding(.leading, 4)
            .padding(.trailing, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(0.055)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .overlay(HoverArea(delay: AppSettings.shared.hoverDelay) {
            if AppSettings.shared.hoverPreviews { onPreview(url, s.title) }
        })
        .help(s.title)
    }

    // MARK: Follow-up

    private var followUpField: some View {
        FollowUpBar(vm: vm, voice: vm.voice, accent: accent.color, large: inWindow)
    }
}

/// Type a follow-up, or click the mic and say it: the question is asked when you stop talking
/// (or click the mic again). Esc cancels listening.
struct FollowUpBar: View {
    @ObservedObject var vm: LensViewModel
    @ObservedObject var voice: VoiceFollowUp
    let accent: Color
    /// The main window's: bigger, with a button that sends.
    var large = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var feelStore = TypingFeelStore.shared
    private var feel: TypingFeel { feelStore.feel }
    private var textSize: Double { large ? max(15.5, feel.size) : feel.size }
    private var radius: CGFloat { large ? 18 : 10 }

    private func send() {
        let q = vm.draft
        vm.draft = ""
        vm.ask(q)
        focused = true
    }

    private var listening: Bool { voice.phase == .listening }

    var body: some View {
        HStack(spacing: 8) {
            if listening {
                Image(systemName: "waveform")
                    .font(.system(size: 11 + (feel.size - 12.5) * 0.4, weight: .semibold))
                    .foregroundStyle(accent)
                    .symbolEffect(.variableColor.iterative, isActive: true)
                    .accessibilityHidden(true)
            } else if !large {
                AcchaMark(size: 12.5 + (feel.size - 12.5) * 0.4, color: accent,
                          bounce: feel.bounce > 0 && !reduceMotion ? vm.draft.count : 0)
            }
            content
            if feel.hint, voice.phase == .idle, let scope = vm.routeGuess(TypingFeel.settled(vm.draft)) {
                RouteChip(scope: scope, accent: accent, size: feel.size, compact: vm.draft.count > 28).transition(.opacity)
            }
            if !voice.isBusy, !large {
                Image(systemName: "return")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(vm.draft.isEmpty ? 0 : 1)
            }
            micButton
            if large, !voice.isBusy { sendButton }
        }
        .padding(.leading, large ? 18 : 12)
        .padding(.trailing, large ? 8 : 6)
        .padding(.vertical, large ? 8 : 5)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(listening ? accent.opacity(scheme == .dark ? 0.16 : 0.09)
                            : Color.primary.opacity(scheme == .dark ? 0.08 : 0.045)))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(listening ? accent.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: listening ? 1 : 0.5))
        .modifier(TypingGlow(radius: radius, draft: listening ? "" : vm.draft, feel: feel, accent: accent, sent: vm.sentTick))
        .animation(.easeOut(duration: 0.2), value: vm.routeGuess(TypingFeel.settled(vm.draft)))
        .onChange(of: vm.draft) { old, new in TypingSounds.key(old, new, feel: feel) }
        .animation(.easeOut(duration: 0.2), value: voice.phase)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var content: some View {
        switch voice.phase {
        case .idle:
            if let note = voice.note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(prompt, text: $vm.draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: textSize))
                    .tint(accent)
                    .background(alignment: .leading) {
                        if feel.ghost, let rest = vm.ghost(vm.draft) { GhostText(draft: vm.draft, rest: rest, size: textSize) }
                    }
                    .accessibilityValue(feel.ghost ? vm.ghost(vm.draft).map { "Suggestion: \(vm.draft)\($0). Press right arrow to accept." } ?? "" : "")
                    .focused($focused)
                    .accessibilityHint("Questions about this page use your screen; anything else searches the web")
                    .disabled(vm.isWorking && vm.opening == .explainOnly)
                    .onSubmit(send)
                    .task {
                        guard vm.opening != .explainOnly else { return }
                        try? await Task.sleep(for: .milliseconds(50))   // once the panel is on screen
                        focused = true
                    }
                    .onChange(of: vm.mode) { focused = true }
                    .onChange(of: vm.focusTick) { focused = true }
            }
        case .preparing(let status):
            Text(status)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .listening, .finishing:
            Text(voice.transcript.isEmpty ? "Listening… ask away" : voice.transcript)
                .font(.system(size: 12.5))
                .foregroundStyle(voice.transcript.isEmpty ? .secondary : .primary)
                .lineLimit(3)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(nil, value: voice.transcript)
        }
    }

    private var prompt: String {
        if let q = vm.queued { return "Next: \(q)" }
        guard vm.choosing else { return "Ask a follow-up…" }
        if !vm.menu.isEmpty { return "Type to ask…" }
        return vm.mode == .ask ? "Ask anything…" : "Or type a question…"
    }

    private var sendButton: some View {
        let empty = vm.draft.trimmed.isEmpty
        return Button(action: send) {
            Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(accent.opacity(empty ? 0.45 : 1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).disabled(empty)
        .help("Ask (Return)").accessibilityLabel("Ask")
    }

    private var micButton: some View {
        Button {
            if vm.choosing { vm.setMode(.ask) }
            voice.toggle()
        } label: {
            ZStack {
                Circle()
                    .fill(listening ? accent : Color.primary.opacity(0.06))
                    .frame(width: 24, height: 24)
                if listening {
                    Circle()
                        .stroke(accent.opacity(0.5), lineWidth: 2)
                        .frame(width: 24, height: 24)
                        .scaleEffect(1 + CGFloat(voice.level) * 0.45)
                        .animation(.easeOut(duration: 0.1), value: voice.level)
                }
                if case .preparing = voice.phase {
                    ProgressView().controlSize(.mini)
                } else if voice.phase == .finishing {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: listening ? "stop.fill" : "mic.fill")
                        .font(.system(size: listening ? 9 : 11, weight: .semibold))
                        .foregroundStyle(listening ? Color.white : Color.secondary)
                }
            }
            .frame(width: 26, height: 26)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(vm.isWorking && !vm.choosing && !voice.isBusy)
        .help(listening ? "Stop and ask (Esc cancels)" : (vm.choosing ? "Ask by voice" : "Ask a follow-up by voice") + ". Right-click to pick the language.")
        .contextMenu { VoiceLanguageMenu() }
    }
}

struct HeaderButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(0.06)))
                .contentShape(Circle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct RailTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary) }
}

/// After a thumb: what was off (for a thumbs down) and a short note in your own words, both optional.
/// The thumb itself is already kept.
private struct FeedbackBox: View {
    @ObservedObject var vm: LensViewModel
    let accent: Color
    let zoom: CGFloat
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if vm.rating == .down {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Rating.reasons, id: \.self, content: chip)
                    }
                    .padding(.horizontal, 14)
                }
            }
            HStack(spacing: 8) {
                TextField(vm.rating == .up ? "What was good? (optional)" : "What should it have said? (optional)", text: $vm.note)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5 * zoom))
                    .tint(accent)
                    .focused($focused)
                    .onSubmit { vm.sendNote() }
                    .accessibilityLabel("Feedback on this answer")
                Button(vm.note.trimmed.isEmpty ? "Done" : "Save") { vm.sendNote() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5 * zoom, weight: .semibold))
                    .foregroundStyle(accent)
                    .help("Return saves, Esc skips")
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(accent.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(accent.opacity(0.28), lineWidth: 0.5))
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 4)
        .task {
            try? await Task.sleep(for: .milliseconds(50))
            focused = true
        }
        .onChange(of: vm.rating) { focused = true }
        .onChange(of: vm.reason) { focused = true }
    }

    private func chip(_ r: String) -> some View {
        let on = vm.reason == r
        return Button { vm.pickReason(r) } label: {
            Text(r).font(.system(size: 11.5 * zoom)).foregroundStyle(on ? Color.white : Color.primary)
                .padding(.horizontal, 9).frame(minHeight: 24 * zoom)
                .background(Capsule().fill(on ? accent : accent.opacity(0.12)))
                .overlay(Capsule().strokeBorder(accent.opacity(0.25), lineWidth: 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)
    }
}

/// A steady colour per site, so the same source always looks the same.
enum SourceTint {
    private static let palette: [Color] = [
        Color(red: 0.31, green: 0.45, blue: 0.98), Color(red: 0.05, green: 0.62, blue: 0.70),
        Color(red: 0.62, green: 0.36, blue: 0.95), Color(red: 0.96, green: 0.50, blue: 0.16),
        Color(red: 0.13, green: 0.66, blue: 0.43), Color(red: 0.90, green: 0.30, blue: 0.48),
    ]
    static func color(for domain: String) -> Color {
        let h = domain.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[h % palette.count]
    }
}

// MARK: - Loading

/// Shimmering placeholder lines in the card's shape while it's being written.
struct LoadingSkeleton: View {
    var status: String
    var accent: Color
    var compact = false
    @State private var phase: CGFloat = -1

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !compact {
                bar(width: 170, height: 18)
                bar(width: 120, height: 10).padding(.bottom, 4)
            }
            bar(width: nil, height: 10)
            bar(width: nil, height: 10)
            bar(width: 210, height: 10).padding(.bottom, compact ? 0 : 6)
            if !compact {
                ForEach(0..<3, id: \.self) { i in
                    HStack(spacing: 12) {
                        bar(width: 64, height: 9)
                        bar(width: [180, 140, 200][i], height: 9)
                    }
                }
            }
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 5, height: 5)
                    .opacity(phase > 0 ? 1 : 0.35)
                Text(status.isEmpty ? "Working…" : status)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.2), value: status)
            }
            .padding(.top, 4)
        }
        .onAppear {
            withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 }
        }
    }

    private func bar(width: CGFloat?, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(Color.primary.opacity(0.07))
            .overlay {
                GeometryReader { g in
                    LinearGradient(colors: [.clear, Color.primary.opacity(0.08), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: g.size.width * 0.6)
                        .offset(x: phase * g.size.width * 1.2)
                }
                .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
            }
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }
}

// MARK: - Markdown

/// Renders a card: title and kind pill, summary, facts as label/value rows, and a context callout.
/// Line-based, so partial (streaming) text renders as it arrives.
struct CardMarkdown: View {
    let content: CardContent
    let accent: EntityKind
    var isFollowUp = false
    var photo: PersonPhoto?
    var place: PlaceInfo?
    @Environment(\.cardZoom) private var z
    @Environment(\.openURL) private var openURL
    @Environment(\.linkPicked) private var linkPicked
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 0) { heading }
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let photo, content.title != nil, photo.name == PersonPhotos.subject(of: content) {
                    PersonPhotoView(photo: photo, accent: accent.color)
                        .padding(.top, 4)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                    view(for: block, previous: i > 0 ? blocks[i - 1] : nil)
                        .transition(.opacity.combined(with: .offset(y: 3)))
                }
            }
            .padding(.top, content.title == nil ? 0 : 10)
            if let place, content.title != nil, place.name == Places.subject(of: content)?.name {
                PlaceView(place: place, accent: accent.color)
                    .textSelection(.disabled)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.22), value: blocks.count)
    }

    /// The name, then its type and what it is.
    @ViewBuilder private var heading: some View {
            if let title = content.title {
                Text(title)
                    .font(.system(size: 21 * z, weight: .bold))
                    .tracking(-0.3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                    .transition(.opacity)
            }
            if let kind = content.kind {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if !kind.label.isEmpty {
                        HStack(spacing: 4) {
                            KindGlyph(symbol: kind.symbol, size: 8.5 * z, color: kind.color)
                            Text(kind.label)
                                .font(.system(size: 11.5 * z, weight: .semibold))
                        }
                        .foregroundStyle(kind.color)
                        .brightness(scheme == .dark ? 0.18 : -0.12)   // the label stands off its own tinted pill
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(kind.color.opacity(0.14)))
                        .overlay(Capsule().strokeBorder(kind.color.opacity(0.25), lineWidth: 0.5))
                        .fixedSize()
                    }
                    if let identity = content.identity {
                        linked(identity, size: 12.5 * z, color: .secondaryLabelColor) {
                            inline(identity)
                                .font(.system(size: 12.5 * z))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 6)
                .transition(.opacity)
            }
    }

    enum Block: Equatable {
        case heading(String)
        case paragraph(String)
        case fact(label: String, value: String)
        case bullet(String)
        case context(String)
        case note(String)
    }

    /// What it means on your page comes first: the one thing a dictionary can't say. The prompt asks for it there;
    /// cards saved before that have it last.
    private var blocks: [Block] {
        let all = parsed
        guard let i = all.firstIndex(where: { if case .context = $0 { true } else { false } }), i > 0 else { return all }
        var out = all
        out.insert(out.remove(at: i), at: 0)
        return out
    }

    private var parsed: [Block] {
        content.body.compactMap { raw in
            let l = raw.trimmed
            if l.isEmpty || l == "---" { return nil }
            if l.hasPrefix("#") { return .heading(l.drop(while: { $0 == "#" }).trimmed) }
            if l.hasPrefix("- ") || l.hasPrefix("* ") || l.hasPrefix("• ") {
                let item = String(l.dropFirst(2)).trimmed
                if let (label, value) = Self.labelled(item) { return .fact(label: label, value: value) }
                return .bullet(item)
            }
            if let (label, value) = Self.labelled(l), label.lowercased().hasPrefix("in this context") {
                return .context(value)
            }
            // An answer to a question can end with how to say the name, outside the card's list.
            if let (label, value) = Self.labelled(l), Pronunciation.isLabel(label) { return .fact(label: label, value: value) }
            if l.hasPrefix("_") && l.hasSuffix("_") && l.count > 2 { return .note(String(l.dropFirst().dropLast())) }
            return .paragraph(l)
        }
    }

    /// `**Label:** value` → (Label, value).
    static func labelled(_ s: String) -> (String, String)? {
        guard s.hasPrefix("**") else { return nil }
        let rest = s.dropFirst(2)
        guard let end = rest.range(of: "**") else { return nil }
        var label = String(rest[..<end.lowerBound]).trimmed
        var value = String(rest[end.upperBound...]).trimmed
        if label.hasSuffix(":") { label.removeLast() } else if value.hasPrefix(":") { value = String(value.dropFirst()).trimmed } else { return nil }
        guard !label.isEmpty, label.count <= 28 else { return nil }
        return (label, value)
    }

    @ViewBuilder
    private func view(for block: Block, previous: Block?) -> some View {
        switch block {
        case .heading(let t):
            Text(t)
                .font(.system(size: 12 * z, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 12)
                .padding(.bottom, 4)
        case .paragraph(let t):
            linked(t, size: 13.5 * z, color: .cardText90, lineSpacing: 2.5) {
                inline(t)
                    .font(.system(size: 13.5 * z))
                    .lineSpacing(2.5)
                    .foregroundStyle(.primary.opacity(0.9))
            }
            .padding(.bottom, 10)
        case .fact(let label, let value):
            VStack(spacing: 0) {
                if case .fact = previous {} else { Hairline().padding(.bottom, 0) }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(label)
                        .font(.system(size: 12 * z))
                        // Never break inside a word ("Headquarter-s"): shrink a long one instead.
                        .lineLimit(label.split(separator: " ").count)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(.secondary)
                        .frame(width: min(84 * z, 140), alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    factValue(label: label, value: value)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 7)
                Hairline()
            }
        case .bullet(let t):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(accent.color.opacity(0.8)).frame(width: 4.5, height: 4.5)
                    .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 1 }
                linked(t, size: 13 * z, color: .labelColor) {
                    inline(t).font(.system(size: 13 * z))
                }
            }
            .padding(.vertical, 3)
        case .context(let t):
            HStack(alignment: .top, spacing: 0) {
                RoundedRectangle(cornerRadius: 1.5).fill(accent.color.gradient).frame(width: 3)
                VStack(alignment: .leading, spacing: 3) {
                    Text("What it means here")
                        .font(.system(size: 11.5 * z, weight: .semibold))
                        .foregroundStyle(accent.color)
                    linked(t, size: 12.5 * z, color: .cardText88) {
                        inline(t)
                            .font(.system(size: 12.5 * z))
                            .foregroundStyle(.primary.opacity(0.88))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                Spacer(minLength: 0)
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accent.color.opacity(0.08)))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.bottom, 12)
        case .note(let t):
            linked(t, size: 12 * z, italic: true, color: .secondaryLabelColor) {
                inline(t)
                    .font(.system(size: 12 * z))
                    .italic()
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)
        }
    }

    /// Most values are text; ratings are chips, and how to say a name has a button that says it.
    @ViewBuilder
    private func factValue(label: String, value: String) -> some View {
        let l = label.lowercased()
        if l.hasPrefix("rating") || l == "reviews", RatingChips.parse(value).count > 1 {
            RatingChips(value: value, accent: accent.color)
        } else if Pronunciation.isLabel(label) {
            let p = Pronunciation(value)
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.respelling).font(.system(size: 13 * z, weight: .semibold)).foregroundStyle(.primary.opacity(0.92))
                    if let lang = p.language {
                        Text([lang, p.native].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11.5 * z)).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                SayItButton(pronunciation: p, name: content.title.map { SourceLinks.plain($0) }, accent: accent.color)
            }
        } else {
            linked(value, size: 12.5 * z, color: .cardText92) {
                inline(value)
                    .font(.system(size: 12.5 * z))
                    .foregroundStyle(.primary.opacity(0.92))
            }
        }
    }

    /// Text with source links in it is drawn by `LinkText`, so hovering a link can open its page; other text stays a SwiftUI Text.
    @ViewBuilder
    private func linked<V: View>(_ s: String, size: CGFloat, italic: Bool = false, color: NSColor, lineSpacing: CGFloat = 0,
                                 @ViewBuilder plain: () -> V) -> some View {
        if s.contains("](http") {
            LinkText(markdown: s, size: size, italic: italic, color: color, linkColor: NSColor(accent.color),
                     lineSpacing: lineSpacing, open: { openURL($0) },
                     picked: linkPicked.call)
                .fixedSize(horizontal: false, vertical: true)
                // SwiftUI doesn't ask an AppKit view for its baseline: give it, so fact rows and bullets line up.
                .alignmentGuide(.firstTextBaseline) { _ in LinkText.baseline(size: size) }
        } else {
            plain().fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inline(_ s: String) -> Text {
        if let a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(a)
        }
        return Text(s)
    }
}

/// Told which linked words were picked just before `openURL` opens their page (see `LensViewModel.focus(for:)`).
struct LinkPicked {
    var call: (URL, String, String) -> Void = { _, _, _ in }
    init(_ call: @escaping (URL, String, String) -> Void = { _, _, _ in }) { self.call = call }
}

private struct LinkPickedKey: EnvironmentKey { static let defaultValue = LinkPicked() }

extension EnvironmentValues {
    var linkPicked: LinkPicked {
        get { self[LinkPickedKey.self] }
        set { self[LinkPickedKey.self] = newValue }
    }
}
