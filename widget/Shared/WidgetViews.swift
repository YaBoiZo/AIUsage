import SwiftUI
import WidgetKit

// MARK: - Palette

enum Palette {
    static let bg = Color(hex: "#0E0F12")!
    static let bgTop = Color(hex: "#1A1C22")!
    static let card = Color.white.opacity(0.045)
    static let cardStroke = Color.white.opacity(0.07)
    static let textHigh = Color(hex: "#F2F3F5")!
    static let textMid = Color(hex: "#A3A9B2")!
    static let textLow = Color(hex: "#676D77")!
    static let track = Color.white.opacity(0.08)
    static let warn = Color(hex: "#FFB340")!
    static let danger = Color(hex: "#FF3B30")!
    static let fallbackAccent = Color(hex: "#8E9BFF")!

    /// Same green -> yellow -> red ramp as the Stats menu bar item, driven by
    /// what is LEFT: plenty left is green, nearly out is red.
    static func health(_ remaining: Double) -> Color {
        let used = 1 - max(0, min(1, remaining / 100))
        let green = (0.20, 0.80, 0.35), yellow = (1.00, 0.80, 0.00), red = (1.00, 0.23, 0.19)
        func mix(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ t: Double) -> Color {
            Color(.sRGB, red: a.0 + (b.0 - a.0) * t, green: a.1 + (b.1 - a.1) * t,
                  blue: a.2 + (b.2 - a.2) * t, opacity: 1)
        }
        return used < 0.5 ? mix(green, yellow, used / 0.5) : mix(yellow, red, (used - 0.5) / 0.5)
    }
}

// MARK: - Building blocks

/// Activity-style ring, filled by budget REMAINING.
struct Ring: View {
    let remaining: Double
    let accent: Color
    var lineWidth: CGFloat = 8
    var dimmed = false

    var body: some View {
        let fraction = max(0, min(1, remaining / 100))
        ZStack {
            Circle().stroke(Color.white.opacity(0.09), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, fraction))
                .stroke(
                    accent,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                
        }
        .padding(lineWidth / 2)
        .opacity(dimmed ? 0.45 : 1)
    }
}

/// Thin capsule bar, filled by budget REMAINING.
struct Bar: View {
    let remaining: Double
    let accent: Color
    var height: CGFloat = 5
    var dimmed = false

    var body: some View {
        GeometryReader { geo in
            let fraction = max(0, min(1, remaining / 100))
            let width = remaining > 0 ? max(height, geo.size.width * fraction) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule()
                    .fill(accent)
                    .frame(width: width)
            }
        }
        .frame(height: height)
        .opacity(dimmed ? 0.45 : 1)
    }
}

/// Remaining-percent history as a soft area chart.
struct Sparkline: View {
    let points: [Double]
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            if points.count >= 2 {
                let w = geo.size.width, h = geo.size.height
                let step = w / CGFloat(points.count - 1)
                let lo = max(0, (points.min() ?? 0) - 8), hi = min(100, (points.max() ?? 100) + 8)
                let span = max(1, hi - lo)
                let line = Path { p in
                    for (i, v) in points.enumerated() {
                        let pt = CGPoint(x: CGFloat(i) * step, y: h - h * CGFloat((v - lo) / span))
                        i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                    }
                }
                let area = Path { p in
                    p.addPath(line)
                    p.addLine(to: CGPoint(x: w, y: h))
                    p.addLine(to: CGPoint(x: 0, y: h))
                    p.closeSubpath()
                }
                ZStack {
                    area.fill(LinearGradient(colors: [accent.opacity(0.35), accent.opacity(0)],
                                             startPoint: .top, endPoint: .bottom))
                    line.stroke(accent, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
}

struct HealthDot: View {
    let remaining: Double
    var body: some View {
        Circle().fill(Palette.health(remaining)).frame(width: 6, height: 6)
            .shadow(color: Palette.health(remaining).opacity(0.8), radius: 2)
    }
}

private struct Chip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 7.5, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(Capsule().fill(color.opacity(0.15)))
    }
}

private extension UsageWindow {
    var shortLabel: String {
        switch id {
        case "5h": return "5H"
        case "7d": return "WEEK"
        default:
            return label.replacingOccurrences(of: " session", with: "").uppercased()
        }
    }
}

// MARK: - Entry point view

struct AIUsageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: Snapshot?

    var body: some View {
        Group {
            if let snapshot, !snapshot.active.isEmpty {
                switch family {
                case .systemSmall: SmallView(snapshot: snapshot)
                case .systemLarge, .systemExtraLarge: LargeView(snapshot: snapshot)
                default: MediumView(snapshot: snapshot)
                }
            } else {
                EmptyState()
            }
        }
        .containerBackground(for: .widget) { Color.black }
    }
}

private struct EmptyState: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Palette.textLow)
            Text("No usage data yet")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.textMid)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Header: View {
    let snapshot: Snapshot

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("AI Usage")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.textHigh)
            Spacer()
            Text(Format.age(snapshot.generatedAt))
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.textLow)
        }
    }
}

// MARK: - Limits helpers

private extension Provider {
    var sessionWindow: UsageWindow? { windows.first { $0.id == "5h" } }
    var weekWindow: UsageWindow? { windows.first { $0.id == "7d" } }
    /// The big ring: the session when there is one, else the only window.
    var outer: UsageWindow? { sessionWindow ?? windows.first }
    /// The thin inner ring: the week, only when the session is the outer one.
    var inner: UsageWindow? { sessionWindow == nil ? nil : weekWindow }
}

private extension UsageWindow {
    /// Seconds until empty at the current even rate, only if before reset.
    var runsOutIn: TimeInterval? {
        guard let reset = resetDate, usedPercent > 0 else { return nil }
        let duration: TimeInterval = id == "5h" ? 5 * 3600 : id == "7d" ? 7 * 86400 : 0
        let untilReset = reset.timeIntervalSinceNow
        let elapsed = duration - untilReset
        guard duration > 0, untilReset > 0, elapsed > duration * 0.08 else { return nil }
        let left = remainingPercent / (usedPercent / elapsed)
        return left < untilReset ? left : nil
    }
    var noun: String { id == "5h" ? "Session" : id == "7d" ? "Week" : label }
}

/// Session ring outside, week ring inside, number in the middle.
private struct DualRing: View {
    let provider: Provider
    var size: CGFloat = 64

    var body: some View {
        let accent = provider.accentColor
        let outerWidth = size * 0.094, innerWidth = size * 0.05
        ZStack {
            FlatRing(value: provider.needsSignIn ? 0 : provider.outer?.remainingPercent ?? 0,
                     color: accent, width: outerWidth)
            if let inner = provider.inner, !provider.needsSignIn {
                FlatRing(value: inner.remainingPercent, color: accent.opacity(0.6), width: innerWidth)
                    .padding(outerWidth + innerWidth + 2.5)
            }
            if provider.needsSignIn {
                Image(systemName: "lock.fill")
                    .font(.system(size: size * 0.2, weight: .semibold))
                    .foregroundStyle(Palette.textMid)
            } else {
                PercentText(value: provider.outer?.remainingPercent ?? 0, size: size * 0.235)
            }
        }
        .frame(width: size, height: size)
        .opacity(provider.isStale ? 0.85 : 1)
    }
}

private struct FlatRing: View {
    let value: Double
    let color: Color
    let width: CGFloat

    var body: some View {
        let fraction = max(0, min(1, value / 100))
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: width)
            Circle()
                .trim(from: 0, to: max(0.002, fraction))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(width / 2)
    }
}

/// "92%" with a smaller percent sign, like Apple's Batteries widget.
private struct PercentText: View {
    let value: Double
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0.5) {
            Text(String(format: "%.0f", value))
                .font(.system(size: size, weight: .semibold))
            Text("%")
                .font(.system(size: size * 0.62, weight: .semibold))
                .foregroundStyle(Palette.textMid)
        }
        .foregroundStyle(Palette.textHigh)
        .monospacedDigit()
        .minimumScaleFactor(0.7)
        .lineLimit(1)
    }
}

/// One caption line under a ring: refill time, or an amber warning.
private func caption(for p: Provider) -> (text: String, warn: Bool) {
    if p.needsSignIn { return ("Sign in", true) }
    if let w = p.windows.compactMap({ w in w.runsOutIn.map { (w, $0) } }).min(by: { $0.1 < $1.1 }) {
        let hours = Int(w.1 / 3600)
        let when = hours >= 1 ? "\(hours)h" : (Format.compact(w.1) ?? "now")
        return ("\(w.0.noun) runs out in \(when)", true)
    }
    guard let outer = p.outer else { return ("No data", false) }
    guard let short = Format.resetShort(outer) else { return (outer.noun, false) }
    return ("\(outer.id == "5h" ? "Refills" : "Resets") in \(short)", false)
}

// MARK: - Small: nested rings, one per provider

private struct SmallView: View {
    let snapshot: Snapshot

    var body: some View {
        let rings = Array(snapshot.active.filter(\.hasData).prefix(3))
        VStack(alignment: .leading, spacing: 8) {
            Header(snapshot: snapshot)
            ZStack {
                ForEach(Array(rings.enumerated()), id: \.element.id) { i, p in
                    FlatRing(value: p.outer?.remainingPercent ?? 0, color: p.accentColor, width: 7)
                        .padding(CGFloat(i) * 10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 0) {
                ForEach(rings) { p in
                    HStack(spacing: 3) {
                        Circle().fill(p.accentColor).frame(width: 5, height: 5)
                        Text(Format.percent(p.outer?.remainingPercent ?? 0))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.textHigh)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .monospacedDigit()
        }
    }
}

// MARK: - Medium: one column per provider

private struct MediumView: View {
    let snapshot: Snapshot

    var body: some View {
        VStack(spacing: 0) {
            Header(snapshot: snapshot)
            HStack(spacing: 0) {
                ForEach(snapshot.active.prefix(3)) { p in
                    MediumColumn(provider: p)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

private struct MediumColumn: View {
    let provider: Provider

    var body: some View {
        let c = caption(for: provider)
        VStack(spacing: 0) {
            DualRing(provider: provider, size: 64)
                .padding(.bottom, 8)
            Text(provider.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.textHigh)
                .lineLimit(1)
            Text(c.text)
                .font(.system(size: 10))
                .foregroundStyle(c.warn ? Palette.warn : Palette.textMid)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.top, 1)
            Group {
                if let w = provider.inner, !provider.needsSignIn {
                    Text("Week \(Format.percent(w.remainingPercent))")
                } else {
                    Text(provider.outer.map { $0.id == "7d" ? "Weekly limit" : $0.noun } ?? " ")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(Palette.textLow)
            .lineLimit(1)
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity)
        .widgetURL(provider.needsSignIn ? URL(string: "aiusage://signin/\(provider.id)") : nil)
    }
}

// MARK: - Large: full detail cards

private struct LargeView: View {
    let snapshot: Snapshot

    var body: some View {
        VStack(spacing: 8) {
            Header(snapshot: snapshot)
            ForEach(snapshot.active.prefix(3)) { p in
                LargeCard(provider: p)
            }
        }
    }
}

private struct LargeCard: View {
    let provider: Provider

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                Ring(remaining: provider.needsSignIn ? 0 : provider.remainingPercent,
                     accent: provider.accentColor, lineWidth: 6, dimmed: provider.isStale)
                if provider.needsSignIn {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Palette.danger)
                } else {
                    Text(Format.percent(provider.remainingPercent))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(Palette.textHigh)
                        .minimumScaleFactor(0.6)
                }
            }
            .frame(width: 54, height: 54)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text(provider.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.textHigh)
                    if let plan = provider.plan, !plan.isEmpty {
                        Chip(text: plan, color: provider.accentColor)
                    }
                    if provider.isStale { Chip(text: "stale", color: Palette.warn) }
                    Spacer(minLength: 4)
                    if let out = provider.exhaustedDate, out > Date() {
                        Text("out \(Format.relative(out))")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Palette.danger)
                    }
                }

                if provider.needsSignIn {
                    Text("Tap to sign in again")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Palette.danger)
                } else {
                    ForEach(provider.windows.prefix(2)) { win in
                        HStack(spacing: 6) {
                            Text(win.shortLabel)
                                .font(.system(size: 7.5, weight: .bold))
                                .tracking(0.5)
                                .foregroundStyle(Palette.textLow)
                                .frame(width: 30, alignment: .leading)
                            Bar(remaining: win.remainingPercent, accent: provider.accentColor,
                                height: 4, dimmed: provider.isStale)
                            Text(Format.percent(win.remainingPercent))
                                .font(.system(size: 9, weight: .semibold, design: .rounded))
                                .foregroundStyle(Palette.textHigh)
                                .frame(width: 28, alignment: .trailing)
                            Text(Format.resetShort(win) ?? "")
                                .font(.system(size: 8, weight: .medium))
                                .foregroundStyle(Palette.textLow)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                    if provider.remainingTrend.count >= 2 {
                        HStack(spacing: 6) {
                            Text("7D")
                                .font(.system(size: 7.5, weight: .bold))
                                .tracking(0.5)
                                .foregroundStyle(Palette.textLow)
                                .frame(width: 30, alignment: .leading)
                            Sparkline(points: provider.remainingTrend, accent: provider.accentColor)
                                .frame(height: 16)
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.white.opacity(0.05)))
        // A widget cannot launch Terminal - it is sandboxed - so a sign-in tap
        // hands off to the menu bar app, which can.
        .widgetURL(provider.needsSignIn ? URL(string: "aiusage://signin/\(provider.id)") : nil)
    }
}

#if PREVIEW_RENDER
/// Lets a command-line script render each size to PNG for checking layout.
enum PreviewFactory {
    static func view(_ snapshot: Snapshot, size: String) -> AnyView {
        switch size {
        case "small": return AnyView(SmallView(snapshot: snapshot))
        case "large": return AnyView(LargeView(snapshot: snapshot))
        default: return AnyView(MediumView(snapshot: snapshot))
        }
    }
}
#endif
