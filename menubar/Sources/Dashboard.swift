import Charts
import SwiftUI

// MARK: - History

/// Reads ~/.aiusage/history.jsonl (one row per provider window every
/// collector run, kept 30 days) and boils it down for the charts. Only loaded
/// while the dashboard is open, never in the background.
@MainActor
final class HistoryStore: ObservableObject {
    enum Range: String, CaseIterable, Identifiable {
        case day = "24 Hours", week = "7 Days", month = "30 Days"
        var id: String { rawValue }
        var seconds: TimeInterval {
            switch self {
            case .day: return 86400
            case .week: return 7 * 86400
            case .month: return 30 * 86400
            }
        }
    }

    struct Point: Identifiable {
        let date: Date
        let remaining: Double
        var id: Date { date }
    }

    struct Series: Identifiable {
        let windowID: String
        let points: [Point]
        /// How many times this window hit empty in the range.
        let timesOut: Int
        let lowest: Double
        var id: String { windowID }
    }

    /// provider id -> its window series.
    @Published private(set) var series: [String: [Series]] = [:]
    @Published var range: Range = .day { didSet { reload() } }

    func reload() {
        let span = range.seconds
        Task.detached(priority: .utility) {
            let result = Self.compute(span: span)
            await MainActor.run { self.series = result }
        }
    }

    /// Synchronous variant, for the --render-dashboard preview.
    func loadNow() { series = Self.compute(span: range.seconds) }

    nonisolated private static func compute(span: TimeInterval) -> [String: [Series]] {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aiusage/history.jsonl")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        let now = Date().timeIntervalSince1970
        let cutoff = now - span
        // provider -> window -> [(ts, used)]
        var raw: [String: [String: [(Double, Double)]]] = [:]
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ts = row["ts"] as? Double, ts >= cutoff,
                  let provider = row["provider"] as? String,
                  let window = row["window"] as? String,
                  let used = row["used"] as? Double else { continue }
            raw[provider, default: [:]][window, default: []].append((ts, used))
        }
        // ~240 points per line whatever the range: smooth, and cheap to draw.
        let bucket = max(300, span / 240)
        var out: [String: [Series]] = [:]
        for (provider, windows) in raw {
            out[provider] = windows.map { window, samples in
                let sorted = samples.sorted { $0.0 < $1.0 }
                var points: [Point] = []
                var current: (start: Double, sum: Double, count: Int)?
                for (ts, used) in sorted {
                    let start = floor(ts / bucket) * bucket
                    if let c = current, c.start == start {
                        current = (start, c.sum + used, c.count + 1)
                    } else {
                        if let c = current {
                            points.append(Point(date: Date(timeIntervalSince1970: c.start),
                                                remaining: max(0, 100 - c.sum / Double(c.count))))
                        }
                        current = (start, used, 1)
                    }
                }
                if let c = current {
                    points.append(Point(date: Date(timeIntervalSince1970: c.start),
                                        remaining: max(0, 100 - c.sum / Double(c.count))))
                }
                var timesOut = 0
                var wasOut = false
                for (_, used) in sorted {
                    let out = used >= 99.5
                    if out && !wasOut { timesOut += 1 }
                    wasOut = out
                }
                let lowest = sorted.map { 100 - $0.1 }.min() ?? 100
                return Series(windowID: window, points: points, timesOut: timesOut, lowest: max(0, lowest))
            }
            .sorted { order($0.windowID) < order($1.windowID) }
        }
        return out
    }

    nonisolated private static func order(_ id: String) -> Int {
        ["5h": 0, "1d": 1, "24h": 1, "7d": 2, "weekly": 2][id] ?? 3
    }
}

// MARK: - Window content

/// The full view: every provider with both limits, pace, and history.
struct DashboardView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var history: HistoryStore

    private var providers: [Provider] { store.snapshot.providers }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if providers.isEmpty {
                        Text("No AIs configured yet. Add one in Edit Providers…")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 200)
                    }
                    ForEach(providers) { provider in
                        ProviderSection(provider: provider,
                                        series: history.series[provider.id] ?? [],
                                        range: history.range,
                                        isSigningIn: store.signingIn.contains(provider.id),
                                        signIn: {
                                            if let command = provider.authCommand {
                                                store.openSignIn(provider: provider, command: command)
                                            }
                                        })
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 34)
                .padding(.bottom, 28)
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .environment(\.panelVisible, true)
        .onAppear { history.reload() }
        .onChange(of: store.snapshot.generatedAt) { _, _ in history.reload() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AI Usage")
                    .font(.system(size: 26, weight: .bold))
                Text(store.isRefreshing ? "Updating…" : Format.age(store.snapshot.generatedDate).capitalizedFirst)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: $history.range) {
                ForEach(HistoryStore.Range.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)
            Button { store.refresh() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(store.isRefreshing)
            .help("Refresh now")
        }
    }
}

private struct ProviderSection: View {
    let provider: Provider
    let series: [HistoryStore.Series]
    let range: HistoryStore.Range
    let isSigningIn: Bool
    let signIn: () -> Void

    private var accent: Color { provider.accentColor }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            summary
                .frame(width: 290)
            chart
                .frame(maxWidth: .infinity)
        }
    }

    // Left: big ring, name, every limit with its pace.
    private var summary: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                BigGauge(remaining: provider.hasData && !provider.needsSignIn ? provider.primaryRemaining : nil,
                         secondary: provider.hasData && !provider.needsSignIn
                            ? provider.secondaryWindow?.liveRemaining : nil,
                         accent: accent, signedOut: provider.needsSignIn)
                VStack(alignment: .leading, spacing: 3) {
                    Text(provider.name)
                        .font(.system(size: 17, weight: .semibold))
                    if let plan = provider.plan, !plan.isEmpty {
                        Text(plan.prettyPlan)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    if provider.isStale && !provider.needsSignIn {
                        Label("Not updated recently", systemImage: "clock.badge.exclamationmark")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.warn)
                    }
                }
                Spacer(minLength: 0)
            }

            if provider.needsSignIn {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Signed out. Usage can’t refresh until you sign in.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    if isSigningIn {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Sign In", action: signIn).controlSize(.regular)
                    }
                }
            } else {
                ForEach(provider.windows) { window in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(window.label)
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            Text("\(Format.percent(window.liveRemaining)) left")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.Severity(remaining: window.liveRemaining) == .normal
                                                 ? Color.primary
                                                 : Theme.Severity(remaining: window.liveRemaining).textColor)
                        }
                        UsageBar(remaining: window.liveRemaining, accent: accent, height: 6,
                                 marker: window.pace?.evenRemaining)
                        if let pace = window.pace, !provider.isStale {
                            PaceLine(pace: pace, size: 11)
                        }
                        Text(resetLine(window))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .monospacedDigit()
                }
            }
        }
        .padding(16)
        .background(Card())
    }

    // Right: history for the range, one line per limit.
    private var chart: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("History")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                ForEach(series) { s in
                    HStack(spacing: 5) {
                        Capsule()
                            .fill(accent.opacity(s.windowID == "5h" ? 1 : 0.45))
                            .frame(width: 12, height: 3)
                        Text(label(s.windowID))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if series.allSatisfy({ $0.points.count < 2 }) {
                Text("Not enough readings in this range yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                Chart {
                    ForEach(series) { s in
                        ForEach(s.points) { point in
                            LineMark(x: .value("Time", point.date),
                                     y: .value("Left", point.remaining),
                                     series: .value("Limit", s.windowID))
                                .foregroundStyle(accent.opacity(s.windowID == "5h" ? 1 : 0.45))
                                .lineStyle(StrokeStyle(lineWidth: s.windowID == "5h" ? 1.6 : 2,
                                                       lineCap: .round, lineJoin: .round))
                                .interpolationMethod(.monotone)
                        }
                    }
                    if let primary = series.first(where: { $0.windowID == "5h" }) ?? series.first {
                        ForEach(primary.points) { point in
                            AreaMark(x: .value("Time", point.date), y: .value("Left", point.remaining))
                                .foregroundStyle(LinearGradient(colors: [accent.opacity(0.18), accent.opacity(0)],
                                                                startPoint: .top, endPoint: .bottom))
                                .interpolationMethod(.monotone)
                        }
                    }
                }
                .chartYScale(domain: 0...100)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: range == .day ? 6 : 7)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.separator)
                        AxisValueLabel(format: range == .day ? .dateTime.hour() : .dateTime.weekday(.abbreviated).day())
                            .font(.system(size: 10))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.separator)
                        AxisValueLabel {
                            if let v = value.as(Int.self) { Text("\(v)%").font(.system(size: 10)) }
                        }
                    }
                }
                .frame(minHeight: 150)
            }

            HStack(spacing: 18) {
                ForEach(series) { s in
                    Stat(title: "\(label(s.windowID)) ran out",
                         value: s.timesOut == 0 ? "Never" : "\(s.timesOut)×",
                         warn: s.timesOut > 0)
                    Stat(title: "\(label(s.windowID)) lowest", value: Format.percent(s.lowest), warn: s.lowest < 10)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Card())
    }

    private func label(_ windowID: String) -> String {
        if let w = provider.windows.first(where: { $0.id == windowID }) {
            return w.id == "5h" ? "Session" : w.label
        }
        return windowID
    }

    private func resetLine(_ window: UsageWindow) -> String {
        let base = Format.reset(window).capitalizedFirst
        if let clock = Format.resetClock(window) { return "\(base) · \(clock)" }
        return base
    }
}

private struct Stat: View {
    let title: String
    let value: String
    var warn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(warn ? Theme.warn : Color.primary)
                .monospacedDigit()
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

private struct Card: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.primary.opacity(0.045))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
    }
}

/// The panel's ring, larger: session outside, weekly inside.
private struct BigGauge: View {
    let remaining: Double?
    let secondary: Double?
    let accent: Color
    var dimmed = false
    var signedOut = false
    @ViewState private var grown = true

    private func ring(_ value: Double, width: CGFloat, opacity: Double) -> some View {
        Circle()
            .trim(from: 0, to: grown ? max(0.005, min(1, value / 100)) : 0)
            .stroke(accent.opacity((dimmed ? 0.4 : 1) * opacity),
                    style: StrokeStyle(lineWidth: width, lineCap: .round))
            .rotationEffect(.degrees(-90))
    }

    var body: some View {
        ZStack {
            Circle().stroke(Theme.track, lineWidth: 7)
            if let remaining { ring(remaining, width: 7, opacity: 1) }
            if let secondary, !signedOut {
                ZStack {
                    Circle().stroke(Theme.track, lineWidth: 4)
                    ring(secondary, width: 4, opacity: 0.85)
                }
                .padding(11)
            }
            if signedOut {
                Image(systemName: "exclamationmark")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Theme.danger)
            } else if let remaining {
                Text(Format.percent(remaining))
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .frame(width: 78, height: 78)
        .modifier(GrowIn(grown: $grown))
        .animation(.spring(response: 0.6, dampingFraction: 0.85), value: remaining)
    }
}
