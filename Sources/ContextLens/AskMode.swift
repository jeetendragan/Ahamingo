import SwiftUI

/// What a fresh card is for: explaining the thing under the pointer, or answering your question about it.
enum CardMode { case explain, ask }

/// Settings › Experience › When a card opens (defaults `cardOpening`).
enum CardOpening: String, CaseIterable, Identifiable {
    /// Explain at once; typing turns it into a question.
    case explain
    /// Wait for a question (Tab explains instead).
    case ask
    /// No question box until the card is written.
    case explainOnly

    var id: String { rawValue }
    var label: String {
        switch self {
        case .explain: "Explains it, unless I start typing"
        case .ask: "Waits for my question"
        case .explainOnly: "Just explains it"
        }
    }

    static var current: CardOpening {
        CardOpening(rawValue: UserDefaults.standard.string(forKey: "cardOpening") ?? "") ?? .explain
    }

    /// How long to wait for typing before the explanation is requested.
    static var explainDelay: Double { max(0, UserDefaults.standard.double(forKey: "explainDelay")) }
}

enum AskStarters {
    /// The one ready-made choice on a card waiting for a question (⌘1).
    static let summarizeLabel = "Summarize my view"
    static let summarize = summarizeLabel
    static let all = [summarize]

    /// What was asked, with the ready-made choice spelled out: typing "1" or "⌘1" (the shortcut shown
    /// on the button) in a card still waiting for its question means that choice.
    static func expand(_ q: String) -> String {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["1", "⌘1", "cmd1", "cmd+1", "cmd 1"].contains(t) ? summarize : q
    }
}

/// The two chips above the question box while a card can still be either.
struct ModeChips: View {
    @ObservedObject var vm: LensViewModel
    let accent: Color

    var body: some View {
        HStack(spacing: 6) {
            chip("wut?", "text.magnifyingglass", .explain, help: "Explain it")
            chip("ask", "text.bubble", .ask, help: "Ask your own question about it")
            Spacer()
            HStack(spacing: 4) {
                Text("tab")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.07)))
                Text("to switch").font(.system(size: 10.5))
            }
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .animation(.easeOut(duration: 0.18), value: vm.mode)
    }

    private func chip(_ title: String, _ symbol: String, _ mode: CardMode, help: String) -> some View {
        let on = vm.mode == mode
        return Button { vm.setMode(mode) } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(on ? Color.white : Color.secondary)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(on ? AnyShapeStyle(accent.gradient) : AnyShapeStyle(Color.primary.opacity(0.06))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The card's body while it waits for a question: one ready-made choice. AskHints sits by the box below.
struct AskStart: View {
    @ObservedObject var vm: LensViewModel
    let accent: Color
    @Environment(\.cardZoom) private var z
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button { vm.ask(AskStarters.summarize) } label: {
            HStack(spacing: 9) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 13 * z, weight: .semibold))
                    .foregroundStyle(accent)
                Text(AskStarters.summarizeLabel).font(.system(size: 13.5 * z, weight: .medium))
                Spacer()
                Text("⌘1").font(.system(size: 11 * z, design: .rounded)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
    }
}

/// Right above the question box of a card waiting for a question: the two kinds of question it takes.
/// Same symbols as the caption under an answer (ScopeLine).
struct AskHints: View {
    @Environment(\.cardZoom) private var z

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ask a question").font(.system(size: 11 * z, weight: .semibold)).foregroundStyle(.secondary)
            hint("doc.text", "About this page", "“What's the main point?”")
            hint("globe", "Anything else, from the web", "“What is Pasadena?”")
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .transition(.opacity)
    }

    private func hint(_ symbol: String, _ title: String, _ example: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11 * z, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(title).font(.system(size: 12 * z, weight: .semibold))
            Text(example).font(.system(size: 12 * z)).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// Settings › Experience.
struct CardOpeningSection: View {
    @AppStorage("suggestFollowUps") private var suggest = true
    @AppStorage("personPhotos") private var photos = true
    @AppStorage("placeExtras") private var places = true
    @AppStorage("cardSounds") private var sounds = true
    @AppStorage("cardSolidity") private var solidity = CardBackdrop.defaultSolidity

    var body: some View {
        Section("When a card opens") {
            Text("The lookup shortcut explains at once. The ask shortcut opens with Summarize my view and Ask anything: ↑↓ or the mouse picks one, Return runs it, typing asks your own question.")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Card background")
                    Spacer()
                    Text(solidity < 0.05 ? "Glass" : solidity > 0.95 ? "Solid" : "\(Int(solidity * 100))% solid")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: $solidity, in: 0...1, step: 0.05) {
                    EmptyView()
                } minimumValueLabel: {
                    Text("Glass").font(.caption).foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text("Solid").font(.caption).foregroundStyle(.secondary)
                }
                BackdropPreview()
                Text("Glass lets what's behind the card show through; solid hides it. Readable over bright videos and white pages from about 80%.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Play sounds", isOn: $sounds)
                .onChange(of: sounds) { if sounds { CardSounds.shared.play(.fire) } }
            Text("A small pop when a choice starts. Also off when interface sound effects are off in System Settings › Sound.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Suggest questions to ask next", isOn: $suggest)
            Text("After an answer, a few related questions appear above the box. Click one or press ⌘1–3. Uses a short extra request to the fast model.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Show people's photos", isOn: $photos)
            Text("On a card about a person who has a Wikipedia page, their photo from it. Looks the name up on Wikipedia, and only when web search is on. No photo when it isn't clear that the page is about the same person.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Show maps and pictures of places", isOn: $places)
            Text("On a card about a restaurant, bar, museum or other place: pictures from the pages the search found and from Wikipedia, and a map with Directions, which opens Apple Maps. Sends the place's name and address to Apple Maps, and only when web search is on.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A small card over a busy, bright picture, drawn with the real card background, so the slider shows what it does.
struct BackdropPreview: View {
    var fixed: Double?
    var body: some View {
        ZStack {
            // A stand-in for a bright video frame: light sky, warm and dark shapes, a white caption bar.
            LinearGradient(colors: [Color(red: 0.95, green: 0.93, blue: 0.88), Color(red: 0.55, green: 0.62, blue: 0.70)],
                           startPoint: .top, endPoint: .bottom)
            Circle().fill(Color(red: 0.93, green: 0.55, blue: 0.35)).frame(width: 90).offset(x: -110, y: 10)
            RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.15)).frame(width: 70, height: 100).offset(x: 120, y: 20)
            Rectangle().fill(.white).frame(height: 18).offset(y: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text("Siri AI").font(.system(size: 14, weight: .bold))
                Text("PRODUCT · Apple's rebuilt assistant").font(.system(size: 9, weight: .semibold)).foregroundStyle(.purple)
                Text("Rolling out in beta on iOS 27 for iPhone 15 Pro and newer.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(width: 230, alignment: .leading)
            .background(CardBackdrop(accent: .purple, inWindow: true, fixed: fixed).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
        }
        .frame(height: 120)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }
}
