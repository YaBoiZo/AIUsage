import AppKit
import Foundation
import SwiftUI

// MARK: - Snapshot decoding

/// One rate-limit window for a provider (e.g. the 5-hour session window).
/// `usedPercent` is always percent USED, 0-100.
struct UsageWindow: Codable, Identifiable, Equatable {
    let id: String
    let label: String
    let usedPercent: Double
    let resetsAt: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case usedPercent = "used_percent"
        case resetsAt = "resets_at"
    }

    /// Budget left in this window. Providers report *used*; the UI shows
    /// what is left, so the flip lives here and at the bar.
    var remainingPercent: Double { max(0, min(100, 100 - usedPercent)) }

    /// Budget left, treating a window whose reset has passed as full again:
    /// its cached percentage describes a period that has ended.
    var liveRemaining: Double { hasRolledOver ? 100 : remainingPercent }

    var resetDate: Date? {
        guard let resetsAt, resetsAt > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(resetsAt))
    }

    /// How long one period of this window lasts, from its id ("5h", "7d").
    var duration: TimeInterval? {
        let id = self.id.lowercased()
        let table: [String: TimeInterval] = ["5h": 5 * 3600, "1d": 86400, "24h": 86400,
                                             "7d": 7 * 86400, "weekly": 7 * 86400,
                                             "30d": 30 * 86400, "monthly": 30 * 86400]
        if let known = table[id] { return known }
        let num = Double(id.dropLast()) ?? 0
        switch id.last {
        case "h": return num > 0 ? num * 3600 : nil
        case "d": return num > 0 ? num * 86400 : nil
        default: return nil
        }
    }

    /// Where this window stands against using it evenly until the reset.
    var pace: Pace? {
        guard !hasRolledOver, let duration, let reset = resetDate else { return nil }
        let resetIn = reset.timeIntervalSinceNow
        let elapsed = max(0, duration - resetIn)
        let fraction = max(0, min(1, elapsed / duration))
        let evenRemaining = 100 * (1 - fraction)
        // Too early in the period to say anything about the rate.
        guard fraction > 0.04, elapsed > 10 * 60 else {
            return Pace(evenRemaining: evenRemaining, kind: .justReset, runsOutIn: nil, leftAtReset: nil)
        }
        let used = 100 - remainingPercent
        guard used >= 1 else {
            return Pace(evenRemaining: evenRemaining, kind: .unused, runsOutIn: nil, leftAtReset: 100)
        }
        let rate = used / elapsed // percent per second, averaged over the period
        let secondsToEmpty = remainingPercent / rate
        if secondsToEmpty < resetIn {
            return Pace(evenRemaining: evenRemaining, kind: .runningOut,
                        runsOutIn: secondsToEmpty, leftAtReset: 0)
        }
        let left = max(0, remainingPercent - rate * resetIn)
        let kind: Pace.Kind = remainingPercent - evenRemaining > 12 ? .ahead : .onTrack
        return Pace(evenRemaining: evenRemaining, kind: kind, runsOutIn: nil, leftAtReset: left)
    }

    /// "session" / "week", for running text.
    var shortName: String {
        switch id.lowercased() {
        case "5h": return "session"
        case "7d", "weekly": return "week"
        case "1d", "24h": return "day"
        case "30d", "monthly": return "month"
        default: return label.lowercased()
        }
    }

    /// A window whose reset time has passed has already rolled over; the
    /// cached percentage is no longer meaningful.
    var hasRolledOver: Bool {
        guard let resetDate else { return false }
        return resetDate < Date()
    }
}

/// Budget left against an even spend until the reset: will this last?
struct Pace: Equatable {
    enum Kind { case justReset, unused, ahead, onTrack, runningOut }
    /// Percent you would have left right now if you spread use evenly.
    let evenRemaining: Double
    let kind: Kind
    /// Seconds until empty at the current average rate, if before the reset.
    let runsOutIn: TimeInterval?
    /// Projected percent left when the window resets.
    let leftAtReset: Double?

    var isWarning: Bool { kind == .runningOut }

    /// One short line, e.g. "On pace, ~40% left at reset".
    var summary: String {
        switch kind {
        case .justReset: return "Just reset"
        case .unused: return "Not used yet this period"
        case .runningOut:
            return "Runs out \(Format.relative(Date().addingTimeInterval(runsOutIn ?? 0))) at this pace"
        case .ahead:
            return "Plenty to spare, ~\(Format.percent(leftAtReset ?? 0)) left at reset"
        case .onTrack:
            return "On pace, ~\(Format.percent(leftAtReset ?? 0)) left at reset"
        }
    }
}

struct Provider: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let accent: String
    let windows: [UsageWindow]
    let updatedAt: Int?
    let plan: String?
    let detail: String?
    let status: String
    let headlinePercent: Double?
    let needsAuth: Bool?
    let message: String?
    /// Shipped by the collector so the UI never hardcodes a vendor's CLI.
    let authCommand: String?
    /// Percentage points of budget consumed per hour, when measurable.
    let burnPerHour: Double?
    /// When this provider is projected to run out, if before its reset.
    let exhaustedAt: Int?
    /// [[epoch, percent used], ...] over the last day, for the tightest window.
    let trend: [[Double]]?
    let trendWindow: String?

    enum CodingKeys: String, CodingKey {
        case id, name, accent, windows, plan, detail, status, message
        case needsAuth = "needs_auth"
        case authCommand = "auth_command"
        case burnPerHour = "burn_per_hour"
        case exhaustedAt = "exhausted_at"
        case updatedAt = "updated_at"
        case headlinePercent = "headline_percent"
        case trend
        case trendWindow = "trend_window"
    }

    var accentColor: Color { Color(hex: accent) ?? Theme.defaultAccent }

    var updatedDate: Date? {
        guard let updatedAt, updatedAt > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(updatedAt))
    }

    /// Least budget left across this provider's windows - the one that will
    /// actually stop you. headlinePercent is the *most used* window, so the
    /// scarcest remainder is its complement.
    var remainingPercent: Double { max(0, min(100, 100 - (headlinePercent ?? 0))) }

    var isStale: Bool { status == "stale" }
    /// Credentials are gone: the number cannot be refreshed at all, so the UI
    /// must say what to do rather than quietly dim a days-old figure.
    var needsSignIn: Bool { needsAuth ?? false }

    var exhaustedDate: Date? {
        guard let exhaustedAt, exhaustedAt > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(exhaustedAt))
    }
    var hasData: Bool { status != "nodata" && !windows.isEmpty }

    /// The trend as (date, percent LEFT) points, oldest first.
    var trendPoints: [(date: Date, remaining: Double)] {
        (trend ?? []).compactMap { pair in
            guard pair.count == 2 else { return nil }
            return (Date(timeIntervalSince1970: pair[0]), max(0, min(100, 100 - pair[1])))
        }
    }

    /// The window shown first everywhere: the 5-hour session when the provider
    /// has one, since that is the limit you hit day to day. Showing the
    /// tightest window instead made Claude read "weekly" while its session
    /// was full, which looked wrong.
    var primaryWindow: UsageWindow? { windows.first { $0.id == "5h" } ?? tightestWindow }

    /// The other limit worth watching (usually weekly), shown alongside.
    var secondaryWindow: UsageWindow? {
        windows.filter { $0.id != primaryWindow?.id }
            .min(by: { $0.liveRemaining < $1.liveRemaining })
    }

    var primaryRemaining: Double { primaryWindow?.liveRemaining ?? remainingPercent }

    /// The window that is constraining this provider right now.
    var tightestWindow: UsageWindow? { windows.max(by: { $0.usedPercent < $1.usedPercent }) }
}

struct Snapshot: Codable, Equatable {
    let generatedAt: Int
    let providers: [Provider]
    /// How often the collector is supposed to run, per the LaunchAgent.
    let intervalSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case generatedAt = "generated_at"
        case intervalSeconds = "interval_seconds"
        case providers
    }

    var generatedDate: Date? {
        guard generatedAt > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(generatedAt))
    }

    /// The collector should have run by now and has not. Distinguishes a dead
    /// collector from merely unchanging numbers - both otherwise look frozen.
    var collectorStalled: Bool {
        guard let generatedDate else { return false }
        let expected = TimeInterval(intervalSeconds ?? 300)
        return Date().timeIntervalSince(generatedDate) > expected * 3
    }

    static let empty = Snapshot(generatedAt: 0, providers: [], intervalSeconds: nil)
}

// MARK: - Store

/// Reads ~/.aiusage/state.json and keeps the providers healthy on its own:
/// reloads the moment the collector writes, re-collects stale providers, and
/// opens a sign-in in the background when a credential has truly died.
@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var snapshot: Snapshot = .empty
    @Published private(set) var lastLoaded: Date?
    /// Guards against stacking collector processes on repeated clicks.
    @Published private(set) var isRefreshing = false
    /// Providers whose sign-in we opened and are now waiting on.
    @Published private(set) var signingIn: Set<String> = []
    /// Notify at 20% and 10% left, and when a low window refills.
    @Published var lowLimitAlerts: Bool {
        didSet { UserDefaults.standard.set(lowLimitAlerts, forKey: "lowLimitAlerts") }
    }
    /// True while the panel is on screen; gates the panel's animations so
    /// nothing animates in a hidden popover.
    @Published var panelVisible = false
    /// Open a sign-in in Terminal by itself when a provider is signed out.
    @Published var autoSignIn: Bool {
        didSet { UserDefaults.standard.set(autoSignIn, forKey: Keys.autoSignIn) }
    }

    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".aiusage")
    static var stateURL: URL { root.appendingPathComponent("state.json") }
    static var providersURL: URL { root.appendingPathComponent("providers.json") }

    private enum Keys {
        static let autoSignIn = "autoSignIn"
        static func signInOpened(_ id: String) -> String { "signInOpened.\(id)" }
    }

    /// Re-open a sign-in for the same provider no more often than this, so an
    /// ignored login window is not replaced by a new one every few minutes.
    private let signInCooldown: TimeInterval = 6 * 60 * 60
    /// How long to poll quickly after opening a sign-in, waiting for it to land.
    private let signInWatch: TimeInterval = 15 * 60
    private let staleRetry: TimeInterval = 10 * 60
    private let stalledRetry: TimeInterval = 15 * 60
    /// A collector run that takes longer than this is hung; kill it so the
    /// Refresh button can never get stuck "refreshing" forever.
    private let collectorTimeout: TimeInterval = 120

    private var timer: Timer?
    private var fastTimer: Timer?
    private var watcher: DispatchSourceFileSystemObject?
    private var lastStaleRetry: Date = .distantPast
    private var lastStalledRetry: Date = .distantPast
    private var lastData: Data?
    private let collector: URL

    init() {
        autoSignIn = UserDefaults.standard.object(forKey: Keys.autoSignIn) as? Bool ?? true
        lowLimitAlerts = UserDefaults.standard.object(forKey: "lowLimitAlerts") as? Bool ?? true
        collector = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Developer/AIUsage/collector/aiusage_collect.py")
        load()
        refresh()
        watchStateFile()
        // The file watcher delivers new data instantly; this timer only exists
        // so time-based judgements (stale, stalled, rolled over) re-evaluate
        // even when nothing is written. It never spawns the collector itself:
        // the LaunchAgent owns the cadence, so we cannot hammer vendor APIs.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.load(force: true) }
        }
        timer?.tolerance = 10
    }

    /// Interpreter chosen by install.sh. Resolving `python3` off PATH at run
    /// time is unreliable: under launchd's minimal PATH it lands on the
    /// /usr/bin shim, which follows the active Xcode selection.
    private static func resolvedPython() -> String {
        let pin = root.appendingPathComponent("python-path")
        if let raw = try? String(contentsOf: pin, encoding: .utf8) {
            let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return "/usr/bin/python3"
    }

    /// Watch the ~/.aiusage directory, not state.json itself: the collector
    /// replaces the file atomically, which would orphan a watch on the old one.
    private func watchStateFile() {
        let fd = open(Self.root.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.load() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// Re-read the snapshot from disk. Unchanged bytes are skipped unless
    /// `force`, so directory events from unrelated files cost nothing.
    func load(force: Bool = false) {
        guard let data = try? Data(contentsOf: Self.stateURL) else { return }
        if !force, data == lastData { return }
        lastData = data
        guard let decoded = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        if decoded != snapshot { snapshot = decoded }
        lastLoaded = Date()

        Alerts.shared.evaluate(decoded, autoSignIn: autoSignIn, lowLimits: lowLimitAlerts)
        if decoded.collectorStalled, let generated = decoded.generatedDate {
            Alerts.shared.postCollectorStalled(age: Date().timeIntervalSince(generated))
        }
        heal(decoded)
    }

    // MARK: Self-healing

    private func heal(_ snapshot: Snapshot) {
        let now = Date()

        // Sign-ins that have landed: stop waiting on them.
        let stillOut = Set(snapshot.providers.filter(\.needsSignIn).map(\.id))
        signingIn.formIntersection(stillOut)
        if signingIn.isEmpty { stopFastPolling() }

        if autoSignIn {
            for provider in snapshot.providers where provider.needsSignIn {
                guard let command = provider.authCommand,
                      !signingIn.contains(provider.id) else { continue }
                let key = Keys.signInOpened(provider.id)
                let last = UserDefaults.standard.double(forKey: key)
                guard now.timeIntervalSince1970 - last > signInCooldown else { continue }
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: key)
                openSignIn(provider: provider, command: command)
            }
        }

        // A dead collector: kick its LaunchAgent rather than wait for a human.
        if snapshot.collectorStalled, now.timeIntervalSince(lastStalledRetry) > stalledRetry {
            lastStalledRetry = now
            restartCollector()
            return
        }

        // Stale but signed in: usually a transient network or throttle blip.
        if snapshot.providers.contains(where: { $0.isStale && !$0.needsSignIn }),
           now.timeIntervalSince(lastStaleRetry) > staleRetry {
            lastStaleRetry = now
            refresh()
        }
    }

    /// Opens the vendor's own login in a background Terminal window. The
    /// login itself happens in the browser, where the user approves it; we
    /// never see or handle the credential.
    func openSignIn(provider: Provider, command: String) {
        signingIn.insert(provider.id)
        runInTerminal(command, activate: false)
        startFastPolling()
    }

    /// Poll the collector quickly while a sign-in is pending, so the panel
    /// flips back to live within a minute of approving it in the browser.
    private func startFastPolling() {
        guard fastTimer == nil else { return }
        let started = Date()
        fastTimer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if Date().timeIntervalSince(started) > self.signInWatch || self.signingIn.isEmpty {
                    self.stopFastPolling()
                } else {
                    self.refresh()
                }
            }
        }
    }

    private func stopFastPolling() {
        fastTimer?.invalidate()
        fastTimer = nil
    }

    // MARK: Collector

    /// Run the collector, then reload.
    func refresh() {
        guard FileManager.default.fileExists(atPath: collector.path), !isRefreshing else {
            load(force: true)
            return
        }
        isRefreshing = true

        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.resolvedPython())
        process.arguments = [collector.path]
        process.standardOutput = FileHandle.nullDevice
        // Same log the LaunchAgent writes to: a failure in an app-started run
        // used to vanish into /dev/null.
        process.standardError = Self.logHandle() ?? FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                self?.isRefreshing = false
                self?.load(force: true)
            }
        }
        do {
            try process.run()
        } catch {
            isRefreshing = false
            load(force: true)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + collectorTimeout) { [weak process] in
            guard let process, process.isRunning else { return }
            process.terminate()
        }
    }

    private static func logHandle() -> FileHandle? {
        let url = root.appendingPathComponent("collector.log")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        handle.seekToEndOfFile()
        return handle
    }

    /// Open Terminal and run `command` in a NEW window, so signing into two
    /// providers gives two independent sessions rather than queueing them.
    ///
    /// Done by opening a `.command` file in Terminal, not by AppleScript:
    /// scripting Terminal needs an Automation permission an ad-hoc signed app
    /// often never gets, and when it is missing the call fails silently -
    /// which is how auto sign-in looked like it did nothing.
    ///
    /// The login itself happens in the browser, where the user approves it;
    /// we never see or handle the credential.
    func runInTerminal(_ command: String, activate: Bool = true) {
        let folder = Self.root.appendingPathComponent("raw/signin", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = command.components(separatedBy: " ").first ?? "signin"
        let script = folder.appendingPathComponent("\(name)-signin.command")
        let body = """
        #!/bin/zsh -l
        clear
        echo "AI Usage: signing you in. Approve it in the browser window that opens."
        echo
        \(command)
        status=$?
        echo
        if [ $status -eq 0 ]; then echo "Done. You can close this window."; else echo "Sign-in did not finish (exit $status)."; fi

        """
        do {
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            return
        }
        guard let terminal = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.Terminal") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: configuration)
    }

    /// Kick the LaunchAgent, then collect immediately. Used when the collector
    /// has stopped, where running it once would not fix a service that has
    /// actually stopped being scheduled.
    func restartCollector() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "-k",
                             "gui/\(getuid())/local.aiusage.collector"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        refresh()
    }

    func openProvidersFile() {
        NSWorkspace.shared.open(Self.providersURL)
    }

    func openLog() {
        NSWorkspace.shared.open(Self.root.appendingPathComponent("collector.log"))
    }

    /// Set by the app delegate, which owns the dashboard window.
    var onOpenDashboard: (() -> Void)?
    func openDashboard() { onOpenDashboard?() }

    static var historyURL: URL { root.appendingPathComponent("history.jsonl") }
}

// MARK: - Formatting

enum Format {
    /// "resets in 2h 14m" / "resets in 46m" / "rolled over"
    static func reset(_ window: UsageWindow) -> String {
        guard let date = window.resetDate else { return "no reset time" }
        let remaining = date.timeIntervalSinceNow
        if remaining <= 0 { return "window rolled over" }

        let minutes = Int(remaining / 60)
        if minutes < 60 { return "resets in \(minutes)m" }

        let hours = minutes / 60
        if hours < 24 {
            let rem = minutes % 60
            return rem == 0 ? "resets in \(hours)h" : "resets in \(hours)h \(rem)m"
        }
        let days = hours / 24
        let rem = hours % 24
        return rem == 0 ? "resets in \(days)d" : "resets in \(days)d \(rem)h"
    }

    /// Absolute reset clock time, e.g. "Sun 3:10 PM".
    static func resetClock(_ window: UsageWindow) -> String? {
        guard let date = window.resetDate, date > Date() else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "h:mm a" : "EEE h:mm a"
        return formatter.string(from: date)
    }

    /// "in 2h 14m" / "in 40m" - for a moment in the future.
    static func relative(_ date: Date) -> String {
        let seconds = date.timeIntervalSinceNow
        if seconds <= 0 { return "now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "in \(minutes)m" }
        let hours = minutes / 60
        if hours < 24 {
            let rem = minutes % 60
            return rem == 0 ? "in \(hours)h" : "in \(hours)h \(rem)m"
        }
        return "in \(hours / 24)d"
    }

    /// A moment, short, in the user's 12/24-hour style: "16:10" or
    /// "4:10 PM" today, "Mon 10:00" otherwise.
    static func when(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = .current
        if Calendar.current.isDateInToday(date) {
            f.setLocalizedDateFormatFromTemplate("jmm")
        } else if date.timeIntervalSinceNow < 6 * 86400 {
            f.setLocalizedDateFormatFromTemplate("EEEjmm")
        } else {
            f.setLocalizedDateFormatFromTemplate("MMMd")
        }
        return f.string(from: date)
    }

    /// "Refills 3:10 AM" for a session, "Resets Thu 5 AM" otherwise.
    static func resetPhrase(_ window: UsageWindow) -> String {
        guard let date = window.resetDate, date > Date() else { return "Refilled" }
        return (window.id == "5h" ? "Refills " : "Resets ") + when(date)
    }

    static func whenReset(_ window: UsageWindow) -> String {
        window.resetDate.map { when($0) } ?? "reset"
    }

    /// "45m", "3h 20m", "32h", "2d 4h".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds / 60))
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 10 { let m = minutes % 60; return m == 0 ? "\(hours)h" : "\(hours)h \(m)m" }
        if hours < 48 { return "\(hours)h" }
        let h = hours % 24
        return h == 0 ? "\(hours / 24)d" : "\(hours / 24)d \(h)h"
    }

    /// "Claude", "Claude and Grok", "Claude, Codex and Grok".
    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    static func age(_ date: Date?) -> String {
        guard let date else { return "never updated" }
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 90 { return "updated just now" }
        let minutes = seconds / 60
        if minutes < 60 { return "updated \(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "updated \(hours)h ago" }
        return "updated \(hours / 24)d ago"
    }

    static func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value)
    }
}

// MARK: - Colour helpers

extension Color {
    init?(hex: String) {
        var raw = hex.trimmingCharacters(in: .whitespaces)
        if raw.hasPrefix("#") { raw.removeFirst() }
        guard raw.count == 6, let value = UInt32(raw, radix: 16) else { return nil }
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }
}
