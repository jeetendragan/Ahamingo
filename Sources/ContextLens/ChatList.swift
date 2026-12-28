import SwiftUI

/// Previous chats (CardHistory), searchable: the list behind a card's clock button, beside an almost-full card,
/// in the menu bar's list and down the side of the main window.
struct ChatList: View {
    @ObservedObject var vm: HistoryModel
    @ObservedObject var store = CardHistory.shared
    let accent: Color
    /// The chat that's showing.
    var current: UUID?
    /// Narrow: a title and where it was, no line from the answer.
    var narrow = false
    /// Type to search right away.
    var focus = true
    /// Just the titles, for the main window.
    var titles = false
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @StateObject private var swipe = SwipeRow()
    @State private var spots = SwipeSpots()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                TextField("", text: $vm.query, prompt: Text("Search chats"))
                    .textFieldStyle(.plain).font(.system(size: 13)).focused($focused)
                    .onSubmit { vm.pick() }
                if !vm.query.isEmpty {
                    Button { vm.query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("Clear the search")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05)))
            let list = vm.shown
            if list.isEmpty {
                Text(!store.cards.isEmpty ? "Nothing matches."
                     : CardHistory.enabled ? "Your chats will show up here, so you can come back to them."
                     : "Ahamingo isn't keeping chats. You can turn that on in Settings, under Privacy.")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 12)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { i, c in
                                if i == 0 || !Calendar.current.isDate(c.updated, inSameDayAs: list[i - 1].updated) {
                                    Text(Self.day(c.updated)).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                                        .padding(.horizontal, 6).padding(.top, i == 0 ? 2 : 8).padding(.bottom, 2)
                                }
                                Swipeable(id: c.id, swipe: vm.swipe ?? swipe, spots: spots) { row(i, c) }.id(c.id)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    .background { SwipeArea(swipe: vm.swipe ?? swipe, spots: spots) }
                    .onChange(of: vm.highlighted) { _, i in
                        // Only for the arrow keys: a list that moves under the pointer is hard to click.
                        if vm.byKey, list.indices.contains(i) { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(list[i].id) } }
                    }
                }
            }
        }
        .onAppear {
            swipe.delete = { CardHistory.shared.delete($0) }
            if focus { focused = true }
        }
        .onChange(of: vm.query) { swipe.close() }
        .onChange(of: vm.focusTick) { focused = true }
        .onChange(of: focused) { vm.searching = focused }
        .onDisappear { vm.searching = false }
    }

    private func row(_ i: Int, _ c: SavedCard) -> some View {
        let on = i == vm.highlighted, showing = c.id == current
        let kind = c.kind.map { EntityKind.from(type: $0) }
        let place = [c.host ?? c.app, c.updated.formatted(date: .omitted, time: .shortened),
                     c.turns.count > 1 ? "\(c.turns.count - 1) follow-up\(c.turns.count == 2 ? "" : "s")" : nil]
        return Button { vm.pick(i) } label: {
            HStack(alignment: .top, spacing: 9) {
                if !titles { KindGlyph(symbol: c.turns.first?.question != nil ? "bubble.left.and.text.bubble.right" : kind?.symbol ?? "bubble.left",
                          size: 11.5, weight: .semibold, color: on || showing ? accent : kind?.color ?? .secondary)
                    .frame(width: 18).padding(.top, 1) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(.system(size: 13, weight: showing ? .semibold : .medium)).lineLimit(1)
                    if !narrow, !c.gist.isEmpty {
                        Text(c.gist).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if !titles { Text((narrow ? Array(place.prefix(2)) : place).compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 2)
                if on, vm.searching { Image(systemName: "return").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 2) }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(showing ? accent.opacity(scheme == .dark ? 0.2 : 0.13) : on ? Color.primary.opacity(0.07) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(titles ? place.compactMap { $0 }.joined(separator: " · ") : "")
        .accessibilityAddTraits(showing ? .isSelected : [])
        .onHover { if $0 { vm.byKey = false; vm.highlighted = i } }
        .contextMenu {
            Button("Delete") { swipe.finish(c.id) }
        }
    }

    static func day(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }
}
