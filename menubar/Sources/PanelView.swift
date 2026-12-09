import SwiftUI

/// Runway: how long can I keep going? One line per AI runs from now to that
/// AI's reset; the bright part is how far the budget lasts at the current
/// pace, amber stripes are the stretch you would be out. Built like a system
/// menu: the popover's own material, system type, plain menu rows.
struct PanelView: View {
    @ObservedObject var store: UsageStore
    /// Kept for the --render-panel preview call site.
    var previewExpanded = false

    private var providers: [Provider] { store.snapshot.providers }

    var body: some View {
        // Re-render every 30s while open so countdowns tick; TimelineView
        // stops when the popover closes.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            VStack(alignment: .leading, spacing: 0) {
                hero

                if store.snapshot.collectorStalled {
                    StalledRow(store: store)
                }

                MenuDivider()
                if providers.isEmpty {
                    Text("No AIs configured. Add one in Edit Providers…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                            if index > 0 { Hairline() }
                            Lane(runway: Runway(provider),
                                 isSigningIn: store.signingIn.contains(provider.id),
                                 delay: Double(index) * 0.06,
                                 signIn: { signIn(provider) })
                        }
                    }
                }

                MenuDivider()
                CheckRow(title: "Sign In Automatically", isOn: $store.autoSignIn)
                CheckRow(title: "Low-Limit Alerts", isOn: $store.lowLimitAlerts)
                MenuDivider()
                MenuRow(title: "Open Dashboard…", shortcut: "⌘D") { store.openDashboard() }
                    .keyboardShortcut("d", modifiers: .command)
                MenuRow(title: "Edit Providers…") { store.openProvidersFile() }
                MenuRow(title: "Show Collector Log") { store.openLog() }
                MenuDivider()
                MenuRow(title: "Quit AI Usage", shortcut: "⌘Q") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(.vertical, 6)
        }
        .frame(width: 340)
        .environment(\.panelVisible, store.panelVisible)
    }

    private func signIn(_ provider: Provider) {
        guard let command = provider.authCommand else { return }
        store.openSignIn(provider: provider, command: command)
    }

    // MARK: Hero

    /// The soonest moment any AI runs dry at its current pace.
    private var firstOut: (provider: Provider, window: UsageWindow, date: Date)? {
        providers
            .filter { $0.hasData && !$0.needsSignIn && !$0.isStale }
            .flatMap { p in p.windows.compactMap { w -> (Provider, UsageWindow, Date)? in
                guard let secs = w.pace?.runsOutIn else { return nil }
                return (p, w, Date().addingTimeInterval(secs))
            } }
            .min { $0.2 < $1.2 }
    }

    private var hero: some View {
        let signedOut = providers.filter(\.needsSignIn)
        let out = firstOut
        let eyebrow: String
        let headline: String
        var detail: String
        if let out {
            eyebrow = "YOU’RE COVERED UNTIL"
            headline = Format.when(out.date)
            let others = providers.filter { $0.id != out.provider.id && $0.hasData && !$0.needsSignIn }.map(\.name)
            detail = "\(out.provider.name)’s \(out.window.shortName) runs out first."
            if !others.isEmpty { detail += " \(Format.list(others)) last until they reset." }
        } else if providers.contains(where: { $0.hasData && !$0.needsSignIn }) {
            eyebrow = "YOU’RE COVERED"
            headline = "Until every reset"
            detail = "At this pace nothing runs out before it refills."
        } else {
            eyebrow = "AI USAGE"
            headline = "No readings yet"
            detail = "Usage shows up after the first refresh."
        }
        if !signedOut.isEmpty {
            detail += " \(Format.list(signedOut.map(\.name))) needs you to sign in."
        }

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(eyebrow)
                    .font(.system(size: 11, weight: .semibold))
                    .kerning(0.3)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(store.isRefreshing ? "Updating…" : Format.age(store.snapshot.generatedDate).capitalizedFirst)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .contentTransition(.opacity)
                Button { store.refresh() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.isRefreshing)
                .help("Refresh now")
            }
            Text(headline)
                .font(.system(size: 22, weight: .bold))
                .kerning(-0.4)
                .foregroundStyle(out != nil ? Theme.warn : Color.primary)
                .contentTransition(.opacity)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

// MARK: - Runway model

/// What one lane shows: the limit that decides how long this AI lasts.
private struct Runway {
    let provider: Provider
    /// The window drawn on the line: whichever runs out first, else the
    /// 5-hour session (else the only window).
    let window: UsageWindow?
    let pace: Pace?
    /// 0-1 of the time until reset that the budget covers.
    let fuel: Double

    init(_ provider: Provider) {
        self.provider = provider
        let runningOut = provider.windows
            .compactMap { w in w.pace?.runsOutIn.map { (w, $0) } }
            .min { $0.1 < $1.1 }?.0
        let window = runningOut ?? provider.primaryWindow
        self.window = window
        self.pace = window?.pace
        if let window, let secs = window.pace?.runsOutIn,
           let reset = window.resetDate?.timeIntervalSinceNow, reset > 0 {
            fuel = max(0.02, min(1, secs / reset))
        } else if let window, window.liveRemaining <= 0.5 {
            fuel = 0
        } else {
            fuel = 1
        }
    }

    var other: UsageWindow? { provider.windows.first { $0.id != window?.id } }

    var status: (text: String, warn: Bool) {
        guard let window else { return ("No data", false) }
        if window.liveRemaining <= 0.5 { return ("Out until \(Format.whenReset(window))", true) }
        if let secs = pace?.runsOutIn {
            // Name the limit: two amber lines in one lane must never read alike.
            return ("\(window.shortName.capitalizedFirst) out ~\(Format.when(Date().addingTimeInterval(secs)))", true)
        }
        if pace?.kind == .justReset { return ("Just refilled", false) }
        return ("Lasts to reset", false)
    }
}

// MARK: - Lane

private struct Lane: View {
    let runway: Runway
    let isSigningIn: Bool
    let delay: Double
    let signIn: () -> Void

    private var provider: Provider { runway.provider }

    /// Session first, then week; model-specific extras are left to the dashboard.
    private var shownWindows: [UsageWindow] {
        let main = provider.windows.filter { $0.id == "5h" || $0.id == "7d" }
        return Array((main.isEmpty ? provider.windows : main).prefix(2))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(provider.accentColor).frame(width: 7, height: 7)
                Text(provider.name).font(.system(size: 13, weight: .semibold))
                if provider.isStale && !provider.needsSignIn {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .hoverHint(staleHint)
                }
                Spacer()
                trailing
            }

            if provider.needsSignIn {
                Text(isSigningIn
                     ? "Approve the sign-in in your browser. This updates on its own."
                     : "Signed out. Usage can’t refresh until you sign in.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 5)
            } else if !shownWindows.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(shownWindows.enumerated()), id: \.element.id) { i, w in
                        WindowBar(window: w,
                                  inHeader: w.id == runway.window?.id && w.pace?.runsOutIn != nil,
                                  delay: delay + Double(i) * 0.06)
                    }
                }
                .padding(.top, 8)
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    @ViewBuilder private var trailing: some View {
        if provider.needsSignIn {
            if isSigningIn {
                ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 14, height: 14)
            } else {
                Button("Sign In", action: signIn)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        } else if provider.hasData {
            let status = runway.status
            Text(status.text)
                .font(.system(size: 12))
                .foregroundStyle(status.warn ? Theme.warn : Color.secondary)
                .hoverHint(statusHint)
        } else {
            Text("No Data").font(.system(size: 12)).foregroundStyle(.tertiary)
        }
    }

    private var staleHint: String {
        let when = provider.updatedDate.map { Format.when($0) } ?? "a while ago"
        return "Not updated since \(when), so these numbers may be out of date. AI Usage keeps retrying on its own."
    }

    private var statusHint: String {
        guard let window = runway.window else { return "No usage data yet." }
        if window.liveRemaining <= 0.5 {
            return "\(provider.name)'s \(window.shortName) limit is used up. It comes back \(Format.whenReset(window))."
        }
        if let secs = runway.pace?.runsOutIn {
            let out = Format.when(Date().addingTimeInterval(secs))
            let reset = window.resetDate.map { " It resets \(Format.when($0)), so you'd be out until then." } ?? ""
            return "At your current pace, \(provider.name)'s \(window.shortName) limit runs out around \(out).\(reset)"
        }
        if runway.pace?.kind == .justReset { return "\(provider.name)'s limit just reset, so it's full again." }
        return "At your current pace, \(provider.name) lasts until its limits reset."
    }
}

/// One limit: name, a bar of what's left, the percent, and when it refills
/// (or, in amber, when it runs out at the current pace).
private struct WindowBar: View {
    let window: UsageWindow
    /// The lane header already shows this window running out, so the caption
    /// says when it resets instead of repeating that.
    var inHeader = false
    var delay: Double = 0
    @ViewState private var grown = true

    private var left: Double { max(0, min(100, window.liveRemaining)) }

    private var caption: (text: String, warn: Bool) {
        if window.liveRemaining <= 0.5 { return ("Out until \(Format.whenReset(window))", true) }
        if !inHeader, let secs = window.pace?.runsOutIn {
            return ("Empty ~\(Format.when(Date().addingTimeInterval(secs)))", true)
        }
        return (Format.resetPhrase(window), false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(window.id == "5h" ? "Session" : window.shortName.capitalizedFirst)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .leading)
                GeometryReader { geo in
                    let w = geo.size.width * CGFloat(grown ? left / 100 : 0)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.1))
                        Capsule()
                            .fill(Color.primary.opacity(0.88))
                            .frame(width: left > 0 ? max(6, w) : 0)
                    }
                }
                .frame(height: 6)
                Text(Format.percent(left))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.Severity(remaining: left).textColor == .secondary
                                     ? Color.primary : Theme.Severity(remaining: left).textColor)
                    .frame(width: 34, alignment: .trailing)
            }
            Group {
                if caption.warn && window.liveRemaining > 0.5 {
                    // Amber projection, then the real reset in grey, so the
                    // two never read as the same thing.
                    (Text(caption.text).foregroundColor(Theme.warn)
                     + Text("  ·  \(Format.resetPhrase(window).lowercasedFirst)").foregroundColor(.secondary))
                        .hoverHint("At the rate you've used it this \(window.shortName), it would be empty around \(caption.text.dropFirst(7)). \(Format.resetPhrase(window)) is when it's refilled to 100%.")
                } else {
                    Text(caption.text)
                        .foregroundStyle(caption.warn ? AnyShapeStyle(Theme.warn) : AnyShapeStyle(.tertiary))
                }
            }
            .font(.system(size: 10.5))
            .lineLimit(1)
            .padding(.leading, 60)
        }
        .animation(.spring(response: 0.6, dampingFraction: 0.85), value: left)
        .modifier(GrowIn(grown: $grown, delay: delay))
    }
}

private struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(height: 1)
            .padding(.horizontal, 16)
    }
}

// MARK: - Menu-style controls

/// A menu item with a checkmark, like a system menu's toggles.
private struct CheckRow: View {
    let title: String
    @Binding var isOn: Bool
    @ViewState private var hovering = false

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 0) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .opacity(isOn ? 1 : 0)
                    .frame(width: 18, alignment: .leading)
                Text(title)
                Spacer()
            }
            .font(.system(size: 13))
            .foregroundStyle(hovering ? Color.white : Color.primary)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(hovering ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, 5)
    }
}

/// "On pace, ~40% left at reset" with a status dot.
struct PaceLine: View {
    let pace: Pace
    var size: CGFloat = 10.5

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: size - 1, weight: .semibold))
                .foregroundStyle(color)
            Text(pace.summary)
                .foregroundStyle(pace.isWarning ? Theme.warn : Color.secondary)
            Spacer(minLength: 0)
        }
        .font(.system(size: size))
        .monospacedDigit()
        .lineLimit(1)
    }

    private var icon: String {
        switch pace.kind {
        case .runningOut: return "exclamationmark.circle.fill"
        case .ahead: return "checkmark.circle.fill"
        case .onTrack: return "gauge.with.dots.needle.33percent"
        case .justReset, .unused: return "arrow.counterclockwise.circle"
        }
    }

    private var color: Color {
        switch pace.kind {
        case .runningOut: return Theme.warn
        case .ahead: return Theme.live
        case .onTrack: return Color.secondary
        case .justReset, .unused: return Color.secondary.opacity(0.7)
        }
    }
}

private struct MenuDivider: View {
    var body: some View {
        Rectangle()
            .fill(Theme.separator)
            .frame(height: 1)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
    }
}

private struct MenuRow: View {
    let title: String
    var shortcut: String? = nil
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Color.clear.frame(width: 18)
                Text(title)
                Spacer()
                if let shortcut {
                    Text(shortcut).foregroundStyle(hovering ? Color.white.opacity(0.8) : Color.secondary)
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(hovering ? Color.white : Color.primary)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(hovering ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, 5)
    }
}

private struct StalledRow: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warn)
            VStack(alignment: .leading, spacing: 1) {
                Text("Not Updating")
                    .font(.system(size: 12, weight: .medium))
                Text("Restarting automatically · \(Format.age(store.snapshot.generatedDate))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Retry") { store.restartCollector() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Theme.warn.opacity(0.12)))
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }
}

// MARK: - Text helpers

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }

    /// lowercase plan ids get a capital first letter; mixed-case names stay as written.
    var prettyPlan: String {
        self == lowercased() ? capitalizedFirst : self
    }
}

// MARK: - Hover hint

/// A small explanation bubble that appears after resting the pointer on a
/// view. Tooltips (`.help`) don't show inside a menu bar popover, so this
/// uses a tiny popover of its own.
private struct HoverHint: ViewModifier {
    let text: String
    @ViewState private var hovering = false
    @ViewState private var shown = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        if hovering { shown = true }
                    }
                } else {
                    shown = false
                }
            }
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                Text(text)
                    .font(.system(size: 11.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 220, alignment: .leading)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
            }
    }
}

extension View {
    func hoverHint(_ text: String) -> some View { modifier(HoverHint(text: text)) }
}
