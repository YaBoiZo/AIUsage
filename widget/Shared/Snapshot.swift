import Foundation
import SwiftUI

// Standalone copy of the snapshot model. The widget extension runs in its own
// process and cannot pull in the menu bar app's AppKit-dependent store, so the
// decoding types are duplicated here deliberately rather than shared.

struct UsageWindow: Codable, Identifiable, Equatable {
    let id: String
    let label: String
    let usedPercent: Double
    let resetsAt: Int?

    enum CodingKeys: String, CodingKey {
        case id, label
        case usedPercent = "used_percent"
        case resetsAt = "resets_at"
    }

    /// Providers report percent *used*; the UI shows what is LEFT.
    var remainingPercent: Double { max(0, min(100, 100 - usedPercent)) }

    var resetDate: Date? {
        guard let resetsAt, resetsAt > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(resetsAt))
    }
}

struct Provider: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let accent: String
    let windows: [UsageWindow]
    let updatedAt: Int?
    let plan: String?
    let status: String
    let headlinePercent: Double?
    let needsAuth: Bool?
    let message: String?
    /// [[epoch, usedPercent]] history for the sparkline; optional so an old
    /// collector (or a null in the array) never breaks decoding.
    var trend: [[Double]]? = nil
    var exhaustedAt: Int? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, accent, windows, plan, status, message, trend
        case needsAuth = "needs_auth"
        case updatedAt = "updated_at"
        case headlinePercent = "headline_percent"
        case exhaustedAt = "exhausted_at"
    }

    /// Remaining-percent points for the sparkline, oldest first.
    var remainingTrend: [Double] {
        (trend ?? []).compactMap { $0.count >= 2 ? max(0, min(100, 100 - $0[1])) : nil }
    }

    var exhaustedDate: Date? {
        guard let exhaustedAt, exhaustedAt > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(exhaustedAt))
    }

    var accentColor: Color { Color(hex: accent) ?? Palette.fallbackAccent }
    var isStale: Bool { status == "stale" }
    var needsSignIn: Bool { needsAuth ?? false }
    var hasData: Bool { !windows.isEmpty }
    var headline: Double { headlinePercent ?? 0 }
    /// Least budget left across this provider's windows.
    var remainingPercent: Double { max(0, min(100, 100 - headline)) }
}

extension Provider {
    /// Lenient decode: the optional extras must never cost us the whole snapshot.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        accent = (try? c.decode(String.self, forKey: .accent)) ?? "#8E9BFF"
        windows = (try? c.decode([UsageWindow].self, forKey: .windows)) ?? []
        updatedAt = try? c.decode(Int.self, forKey: .updatedAt)
        plan = try? c.decode(String.self, forKey: .plan)
        status = (try? c.decode(String.self, forKey: .status)) ?? "ok"
        headlinePercent = try? c.decode(Double.self, forKey: .headlinePercent)
        needsAuth = try? c.decode(Bool.self, forKey: .needsAuth)
        message = try? c.decode(String.self, forKey: .message)
        trend = (try? c.decode([[Double?]].self, forKey: .trend))?
            .compactMap { row in row.count >= 2 ? row.compactMap { $0 } : nil }
            .filter { $0.count >= 2 }
        exhaustedAt = (try? c.decode(Int.self, forKey: .exhaustedAt))
            ?? (try? c.decode(Double.self, forKey: .exhaustedAt)).map { Int($0) }
    }
}

struct Snapshot: Codable, Equatable {
    let generatedAt: Int
    let providers: [Provider]

    enum CodingKeys: String, CodingKey {
        case generatedAt = "generated_at"
        case providers
    }

    static let placeholder = Snapshot(
        generatedAt: Int(Date().timeIntervalSince1970),
        providers: [
            Provider(id: "claude", name: "Claude", accent: "#D97757",
                     windows: [
                        UsageWindow(id: "5h", label: "5-hour session", usedPercent: 42, resetsAt: nil),
                        UsageWindow(id: "7d", label: "Weekly", usedPercent: 18, resetsAt: nil),
                     ],
                     updatedAt: Int(Date().timeIntervalSince1970), plan: nil,
                     status: "ok", headlinePercent: 42,
                     needsAuth: false, message: nil),
            Provider(id: "codex", name: "Codex", accent: "#4A9EFF",
                     windows: [
                        UsageWindow(id: "5h", label: "5-hour session", usedPercent: 7, resetsAt: nil),
                        UsageWindow(id: "7d", label: "Weekly", usedPercent: 19, resetsAt: nil),
                     ],
                     updatedAt: Int(Date().timeIntervalSince1970), plan: nil,
                     status: "ok", headlinePercent: 19,
                     needsAuth: false, message: nil),
        ]
    )

    var active: [Provider] { providers.filter { $0.hasData || $0.needsSignIn } }

    /// The provider with the least left - the one that will actually stop you.
    var mostConstrained: Provider? {
        active.filter(\.hasData).min(by: { $0.remainingPercent < $1.remainingPercent })
    }
}

enum SnapshotLoader {
    /// Both the host app and the widget extension are sandboxed, so each reads
    /// the copy the collector mirrors into its own container.
    ///
    /// Under App Sandbox, `homeDirectoryForCurrentUser` returns the *container*
    /// rather than the real home, so an absolute ~/Library/Containers/... path
    /// resolves to a doubled-up path that does not exist. Ask the system for
    /// the Documents directory instead and let it resolve per-container.
    static var searchPaths: [URL] {
        var paths: [URL] = []

        if let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first {
            paths.append(documents.appendingPathComponent("state.json"))
        }

        // Unsandboxed fallback. getpwuid gives the real home even inside a
        // sandbox, where NSHomeDirectory() would not.
        if let raw = getpwuid(getuid())?.pointee.pw_dir {
            let home = URL(fileURLWithPath: String(cString: raw))
            paths.append(home.appendingPathComponent(".aiusage/state.json"))
        }

        return paths
    }

    static func load() -> Snapshot? {
        for url in searchPaths {
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
            else { continue }
            return snapshot
        }
        return nil
    }
}

// MARK: - Formatting

enum Format {
    static func percent(_ value: Double) -> String { String(format: "%.0f%%", value) }

    static func reset(_ window: UsageWindow) -> String {
        guard let date = window.resetDate else { return "" }
        let remaining = date.timeIntervalSinceNow
        if remaining <= 0 { return "rolled over" }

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

    /// Compact "2h 10m" / "3d 4h" until reset, nil when unknown.
    static func resetShort(_ window: UsageWindow) -> String? {
        guard let date = window.resetDate else { return nil }
        return compact(date.timeIntervalSinceNow)
    }

    static func relative(_ date: Date) -> String {
        "in " + (compact(date.timeIntervalSinceNow) ?? "now")
    }

    static func compact(_ seconds: TimeInterval) -> String? {
        guard seconds > 0 else { return "now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h \(minutes % 60)m" }
        let days = hours / 24
        return hours % 24 == 0 ? "\(days)d" : "\(days)d \(hours % 24)h"
    }

    static func age(_ epoch: Int) -> String {
        guard epoch > 0 else { return "no data" }
        let seconds = Int(Date().timeIntervalSince1970) - epoch
        if seconds < 90 { return "just now" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        return "\(hours / 24)d ago"
    }
}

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
