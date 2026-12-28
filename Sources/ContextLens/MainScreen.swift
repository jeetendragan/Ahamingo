import AppKit
import Combine
import SwiftUI

// The app's window opens on this: previous chats and their search on the left, and in the middle the flamingo saying
// hello over the question box. A question asked here is an ordinary card conversation (LensViewModel, drawn by LensView),
// only it's never about the screen, and it's saved with the other chats.

/// The chat in the window, and the ones still being answered after you moved on.
@MainActor
final class HomeModel: ObservableObject {
    static let shared = HomeModel()

    @Published private(set) var vm: LensViewModel
    /// Bumped to make the flamingo wave: the window opened, or a new chat.
    @Published private(set) var hello = 0
    let chats = HistoryModel()

    var makeClient: () -> (any LLMClient)? = { AppSettings.shared.makeClient() }
    /// Set by the app delegate: open a page beside the window, close those pages, close a floating card with this chat.
    var preview: (LensViewModel, URL, String) -> Void = { _, _, _ in }
    var closePreviews: () -> Void = {}
    var closeCard: (UUID) -> Void = { _ in }

    /// Chats left while their answer was being written. They finish and are saved.
    private var busy: [UUID: LensViewModel] = [:]
    var answering: Bool { vm.isWorking || !busy.isEmpty }
    private var opened = Date()
    /// The chat showing has been in the saved list, so its absence means it was deleted.
    private var listed = false
    private var watch: AnyCancellable?
    private var keys: Any?
    private weak var window: NSWindow?
    /// The middle shows a chat, not a page of settings.
    var onScreen = false

    init() {
        vm = LensViewModel()
        prepare(vm)
        vm.waitInWindow()
        chats.highlighted = -1
        chats.open = { [weak self] in self?.open($0) }
        watch = CardHistory.shared.$cards.receive(on: RunLoop.main).sink { [weak self] _ in self?.listChanged() }
    }

    /// The window was opened: a fresh page, unless something is half typed.
    func welcome() {
        CardHistory.shared.load()
        newChat()
    }

    func newChat() {
        if !vm.choosing {
            leave()
            show(LensViewModel())
            vm.waitInWindow()
        }
        hello += 1
        vm.focusBox()
    }

    func open(_ saved: SavedCard) {
        guard vm.savedID != saved.id else { return }
        if let working = busy.removeValue(forKey: saved.id) {
            leave()
            return show(working)
        }
        guard let client = makeClient() else { return openSettings(.ai) }
        closeCard(saved.id)
        leave()
        show(LensViewModel())
        vm.restore(saved, client: client)
        Metrics.shared.record("history_reopen", ["followUps": max(0, saved.turns.count - 1), "from": "window"])
    }

    /// The window closed: stop listening and reading aloud, let an answer finish.
    func windowClosed() {
        vm.voice.cancel()
        PersonaVoice.shared.stop()
        closePreviews()
    }

    private func prepare(_ new: LensViewModel) {
        new.size = .full
        new.chatsBeside = false
        new.windowClient = { [weak self] in self?.makeClient() }
        new.photoFinder = PhotoFinder()
        new.placeFinder = PlaceFinder()
    }

    private func show(_ new: LensViewModel) {
        prepare(new)
        opened = Date()
        listed = false
        vm = new
        listChanged()
    }

    private func leave() {
        closePreviews()
        guard !vm.choosing else { return vm.cancel() }
        let old = vm, ms = Int(Date().timeIntervalSince(opened) * 1000)
        if old.isWorking {
            old.voice.cancel()
            busy[old.savedID] = old
            old.onDone = { [weak self] done in
                // After this turn of the run loop, a question that was waiting has started.
                DispatchQueue.main.async { if !done.isWorking { self?.busy[done.savedID] = nil } }
            }
        }
        Metrics.shared.record("card_closed", ["lifetimeMs": ms, "followUps": max(0, old.turns.count - 1), "pinned": true,
                                              "previews": 0, "answered": old.answered, "source": old.metricsSource])
        old.logClosed(lifetimeMs: ms, pinned: true, previews: 0)
        if !old.isWorking { old.cancel() }
    }

    /// The chat showing was deleted from the list: back to a new one.
    private func listChanged() {
        let there = CardHistory.shared.cards.contains { $0.id == vm.savedID }
        if there { listed = true } else if listed { newChat() }
    }

    // MARK: Keys

    func attach(_ w: NSWindow) {
        window = w
        guard keys == nil else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.key(event) ?? false } ? nil : event
        }
    }

    func key(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let char = event.charactersIgnoringModifiers?.lowercased()
        if mods == .command, char == "n" { openSettings(.chats); newChat(); return true }
        guard onScreen else { return false }
        if mods == .command, char == "f" {
            UserDefaults.standard.set(true, forKey: "sideList")
            DispatchQueue.main.async { self.chats.focusTick += 1 }
            return true
        }
        if chats.searching, mods.isEmpty {
            switch event.keyCode {
            case 125: chats.move(1); return true
            case 126: chats.move(-1); return true
            case 53:
                chats.query = ""
                chats.highlighted = -1
                vm.focusBox()
                return true
            default: return false
            }
        }
        if vm.feedbackOpen {
            if event.keyCode == 53 { vm.cancelFeedback(); return true }
            return false
        }
        if event.keyCode == 53, vm.voice.isBusy { vm.voice.cancel(); return true }
        if let step = Zoom.step(for: event) {
            UserDefaults.standard.set(Zoom.clamp(Zoom.after(Zoom.saved("cardZoom"), step)), forKey: "cardZoom")
            return true
        }
        if mods == .command, let n = Int(char ?? ""), vm.suggestions.indices.contains(n - 1) { vm.askSuggestion(n - 1); return true }
        if mods.isEmpty, !vm.draft.isEmpty, event.keyCode == 48 || (event.keyCode == 124 && LensController.caretAtEnd(of: vm.draft, in: window)) {
            return vm.acceptGhost()
        }
        return false
    }
}

// MARK: - The middle

struct HomePane: View {
    @ObservedObject var home = HomeModel.shared

    var body: some View {
        HomeChat(vm: home.vm, hello: home.hello)
            .id(ObjectIdentifier(home.vm))
            .onAppear { home.onScreen = true }
            .onDisappear { home.onScreen = false; home.vm.voice.cancel() }
    }
}

private struct HomeChat: View {
    @ObservedObject var vm: LensViewModel
    let hello: Int

    var body: some View {
        if vm.choosing {
            Welcome(vm: vm, hello: hello)
                .overlay(alignment: .topTrailing) { UpdateCorner(first: true) }
                .overlay {
                    GeometryReader { g in
                        UpdateNotice(short: g.size.height < 620)
                            .padding(.horizontal, 36).padding(.bottom, 16)   // the box's own edges
                            .frame(width: g.size.width, height: g.size.height, alignment: .bottom)
                    }
                }
        } else {
            LensView(vm: vm, onClose: {}, onPreview: { HomeModel.shared.preview(vm, $0, $1) }, inWindow: true)
                .overlay(alignment: .topTrailing) { UpdateCorner(first: false) }
                .transition(.opacity)
        }
    }
}

private struct Welcome: View {
    @ObservedObject var vm: LensViewModel
    let hello: Int
    @State private var shortcut = AppSettings.shared.shortcut.label

    var body: some View {
        VStack(spacing: 0) {
            WavingFlamingo(hello: hello, size: 186)
            Text("Here to aha you!").font(.system(size: 30, weight: .bold)).tracking(-0.5)
                .multilineTextAlignment(.center).padding(.top, 14).padding(.bottom, 16)
            FollowUpBar(vm: vm, voice: vm.voice, accent: PersonaStore.active.color, large: true)
                .frame(maxWidth: 580)
            HStack(spacing: 5) {
                Text("Ask me here, or press")
                Text(shortcut).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                Text("anywhere to wake me up")
            }
            .font(.system(size: 13)).foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 24).padding(.bottom, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: .shortcutChanged)) { _ in shortcut = AppSettings.shared.shortcut.label }
        .onAppear { shortcut = AppSettings.shared.shortcut.label }
    }
}

/// The logo's flamingo with a wing. It waves once each time `hello` changes, or when you click it, and is still otherwise.
struct WavingFlamingo: View {
    let hello: Int
    var size: CGFloat = 186
    @State private var since: Date?
    @Environment(\.colorScheme) private var scheme

    private var still: Bool { Motion.reduced || Motion.level < 0.05 }

    var body: some View {
        TimelineView(.animation(paused: since == nil || still)) { time in
            let t = still ? nil : since.map { time.date.timeIntervalSince($0) }
            Canvas { ctx, box in
                ctx.withCGContext { g in
                    // The drawing is 105 × 108 from (8, -8), with room for the hop.
                    g.scaleBy(x: box.width / 105, y: box.height / 108)
                    g.translateBy(x: -8, y: 8)
                    FlamingoArt.wave(at: t.flatMap { $0 < FlamingoArt.waveTime ? $0 : nil }, happy: since != nil,
                                     .init(body: Brand.mark.cgColor, beak: scheme == .dark ? .white : Brand.plum.cgColor,
                                           eye: nil, face: scheme == .dark ? Brand.aha.cgColor : Brand.mark.cgColor), in: g)
                }
            }
        }
        .frame(width: size * 105 / 108, height: size)
        .contentShape(Rectangle())
        .onTapGesture { since = Date() }
        .onAppear { since = Date() }
        .onChange(of: hello) { since = Date() }
        .task(id: since) {
            guard since != nil else { return }
            try? await Task.sleep(for: .seconds(FlamingoArt.waveTime + 0.05))
            if !Task.isCancelled { since = nil }
        }
        .accessibilityElement()
        .accessibilityLabel("The Ahamingo flamingo, smiling and waving")
    }
}

// MARK: - The side

/// Previous chats, or the pages of Settings.
struct SideList: View {
    @Binding var section: SettingsSection
    @ObservedObject var home = HomeModel.shared
    @ObservedObject private var persona = PersonaStore.shared
    static let width: CGFloat = 240

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if section == .chats { Showing(home: home, vm: home.vm) } else {
                SideRow(symbol: "chevron.left", title: "Back to chats") { section = .chats }
                VStack(spacing: 2) {
                    ForEach(SettingsSection.tabs) { s in
                        SideRow(symbol: s.icon, title: s.rawValue, on: s == (section.parent ?? section)) { section = s }
                    }
                }
                Spacer(minLength: 0)
            }
            if section == .chats {
                Hairline()
                SideRow(symbol: "gearshape", title: "Settings") { section = .general }
            }
        }
        .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 10)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background { Color.primary.opacity(0.035).ignoresSafeArea() }
        .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.09)).frame(width: 1).ignoresSafeArea() }
        .onAppear { CardHistory.shared.load() }
    }

    /// Apart, so the row for a new chat follows the chat showing.
    private struct Showing: View {
        let home: HomeModel
        @ObservedObject var vm: LensViewModel
        var body: some View {
            SideRow(symbol: "plus", title: "New chat", on: vm.choosing) { home.newChat() }.help("New chat (⌘N)")
            ChatList(vm: home.chats, accent: PersonaStore.active.color, current: vm.choosing ? nil : vm.savedID, narrow: true, focus: false, titles: true)
        }
    }
}

private struct SideRow: View {
    let symbol: String, title: String
    var on = false
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 18)
                    .foregroundStyle(on ? AnyShapeStyle(PersonaStore.active.color) : AnyShapeStyle(.secondary))
                Text(title).font(.system(size: 13, weight: on ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(on ? PersonaStore.active.color.opacity(0.15) : Color.primary.opacity(over ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
