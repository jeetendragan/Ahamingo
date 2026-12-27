import AppKit
import SwiftUI

/// Zooming a card or a page preview. The last level is remembered, one for each (defaults `cardZoom`, `pageZoom`).
enum Zoom {
    static let levels: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    enum Step { case larger, smaller, reset }

    static func after(_ z: Double, _ step: Step) -> Double {
        switch step {
        case .larger: levels.first { $0 > z + 0.001 } ?? levels.last!
        case .smaller: levels.last { $0 < z - 0.001 } ?? levels.first!
        case .reset: 1
        }
    }

    static func clamp(_ z: Double) -> Double { min(max(z, levels.first!), levels.last!) }

    static func saved(_ key: String) -> Double {
        let z = UserDefaults.standard.double(forKey: key)
        return z > 0 ? clamp(z) : 1
    }

    /// ⌘+ (or ⌘=), ⌘−, ⌘0.
    static func step(for event: NSEvent) -> Step? {
        guard event.modifierFlags.intersection([.command, .option, .control]) == .command else { return nil }
        switch event.charactersIgnoringModifiers {
        case "+", "=": return .larger
        case "-", "_": return .smaller
        case "0": return .reset
        default: return nil
        }
    }
}

private struct CardZoomKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
extension EnvironmentValues {
    /// How much larger a card's text is drawn.
    var cardZoom: CGFloat {
        get { self[CardZoomKey.self] }
        set { self[CardZoomKey.self] = newValue }
    }
}

/// − 100% + in a preview's title bar. Clicking the percentage goes back to 100%.
struct ZoomButtons: View {
    let zoom: Double
    var onStep: (Zoom.Step) -> Void

    var body: some View {
        HStack(spacing: 1) {
            button("minus", "Zoom out (⌘−)", .smaller).disabled(zoom <= Zoom.levels.first!)
            Button { onStep(.reset) } label: {
                Text("\(Int((zoom * 100).rounded()))%")
                    .font(.system(size: 10.5, weight: .medium)).monospacedDigit()
                    .frame(width: 36, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Actual size (⌘0)")
            button("plus", "Zoom in (⌘+)", .larger).disabled(zoom >= Zoom.levels.last!)
        }
        .foregroundStyle(.secondary)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }

    private func button(_ symbol: String, _ help: String, _ step: Zoom.Step) -> some View {
        Button { onStep(step) } label: {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .bold))
                .frame(width: 22, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
}
