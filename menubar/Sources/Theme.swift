import AppKit
import SwiftUI

/// Restraint over decoration: system materials, semantic colours, one accent
/// per provider. Hue means "which AI" and nothing else.
enum Theme {
    static let live = Color(nsColor: .systemGreen)
    static let warn = Color(nsColor: .systemOrange)
    static let danger = Color(nsColor: .systemRed)
    static let defaultAccent = Color(hex: "#7C8CF8")!
    static let track = Color.primary.opacity(0.09)
    static let separator = Color(nsColor: .separatorColor)
    static let rowHover = Color.primary.opacity(0.07)

    /// How close to the limit, shown on the number, never on the bar's hue.
    enum Severity {
        case normal, warning, critical

        init(remaining: Double) {
            switch remaining {
            case ..<10: self = .critical
            case ..<25: self = .warning
            default: self = .normal
            }
        }

        var textColor: Color {
            switch self {
            case .normal: return .secondary
            case .warning: return Theme.warn
            case .critical: return Theme.danger
            }
        }
    }

    /// Neon bloom used by the menu bar icon only while it animates.
    static func glow(remaining: Double) -> (opacity: Double, radius: CGFloat) {
        let fraction = max(0, min(1, remaining / 100))
        return (0.18 + 0.62 * fraction, 1.5 + 4.5 * fraction)
    }
}

/// `@State` without the macro. The Command Line Tools SDK (Swift 6.4) declares
/// `State` as a macro but ships no SwiftUIMacros plugin, so `@State` fails to
/// build without Xcode. Through a typealias it resolves to the plain property
/// wrapper, which behaves identically.
typealias ViewState<Value> = SwiftUI.State<Value>

private struct PanelVisibleKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Whether the panel is on screen. Animations run only while it is.
    var panelVisible: Bool {
        get { self[PanelVisibleKey.self] }
        set { self[PanelVisibleKey.self] = newValue }
    }
}

/// Grows a value in from zero each time the panel opens.
struct GrowIn: ViewModifier {
    @Environment(\.panelVisible) private var visible
    @Binding var grown: Bool
    var delay: Double = 0

    func body(content: Content) -> some View {
        content.onChange(of: visible, initial: true) { _, isVisible in
            guard isVisible else { grown = false; return }
            grown = false
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.75, dampingFraction: 0.85).delay(delay)) {
                    grown = true
                }
            }
        }
    }
}

/// A thin, flat capsule filled with budget REMAINING. Collectors store percent
/// *used*; the flip happens at display time only.
struct UsageBar: View {
    let remaining: Double
    let accent: Color
    var height: CGFloat = 5
    var dimmed: Bool = false
    var delay: Double = 0
    /// Even-pace position (percent left if spread evenly), drawn as a tick.
    var marker: Double? = nil
    @ViewState private var grown = true

    var body: some View {
        GeometryReader { geo in
            let fraction = grown ? max(0, min(1, remaining / 100)) : 0
            // Keep a sliver for a tiny non-zero remainder, so "almost out"
            // reads as a sliver rather than as a broken, empty bar.
            let width = remaining > 0 && grown ? max(height, geo.size.width * fraction) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule()
                    .fill(accent.opacity(dimmed ? 0.4 : 1))
                    .frame(width: width)
                if let marker {
                    let x = geo.size.width * max(0, min(1, marker / 100))
                    Capsule()
                        .fill(Color.primary.opacity(0.7))
                        .frame(width: 2, height: height + 5)
                        .offset(x: min(max(0, x - 1), geo.size.width - 2))
                        .opacity(grown ? 1 : 0)
                }
            }
            .frame(height: height)
        }
        .frame(height: height)
        .animation(.spring(response: 0.6, dampingFraction: 0.85), value: remaining)
        .modifier(GrowIn(grown: $grown, delay: delay))
    }
}

/// A Battery-widget style circle. Outer ring: the 5-hour session (the
/// number in the middle). Inner, thinner ring: the weekly limit, so both are
/// visible at a glance.
struct ProviderGauge: View {
    let name: String
    let remaining: Double?
    var secondary: Double? = nil
    /// e.g. "Weekly 33%", or "Weekly only" for a single-limit provider.
    var caption: String? = nil
    let accent: Color
    var dimmed: Bool = false
    var signedOut: Bool = false
    var delay: Double = 0
    @ViewState private var grown = true

    private func ring(_ value: Double, width: CGFloat, opacity: Double) -> some View {
        Circle()
            .trim(from: 0, to: grown ? max(0.005, min(1, value / 100)) : 0)
            .stroke(accent.opacity((dimmed ? 0.4 : 1) * opacity),
                    style: StrokeStyle(lineWidth: width, lineCap: .round))
            .rotationEffect(.degrees(-90))
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Theme.track, lineWidth: 4)
                if let remaining { ring(remaining, width: 4, opacity: 1) }
                if let secondary, !signedOut {
                    ZStack {
                        Circle().stroke(Theme.track, lineWidth: 2.5)
                        ring(secondary, width: 2.5, opacity: 0.85)
                    }
                    .padding(6.5)
                }
                Group {
                    if signedOut {
                        Image(systemName: "exclamationmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Theme.danger)
                    } else if let remaining {
                        Text(Format.percent(remaining))
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.Severity(remaining: remaining) == .normal
                                             ? Color.primary : Theme.Severity(remaining: remaining).textColor)
                            .contentTransition(.numericText())
                    } else {
                        Text("–").foregroundStyle(.tertiary)
                    }
                }
                .monospacedDigit()
            }
            .frame(width: 50, height: 50)

            VStack(spacing: 1) {
                Text(signedOut ? "Sign In" : name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(signedOut ? Theme.danger : .secondary)
                if let caption, !signedOut {
                    Text(caption)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
            .lineLimit(1)
        }
        .modifier(GrowIn(grown: $grown, delay: delay))
        .animation(.spring(response: 0.6, dampingFraction: 0.85), value: remaining)
    }
}
