import AppKit
import Foundation
import UserNotifications

/// Desktop notifications for things you need to act on.
///
/// The point of these is to reach you when the panel is closed - a warning you
/// only see by opening the panel is no use for a credential that dies quietly.
@MainActor
final class Alerts {
    static let shared = Alerts()

    private var authorized = false
    private var checkedAuthorization = false
    /// What we have already told the user, so a persistent condition that is
    /// re-evaluated every 30 seconds does not notify every 30 seconds.
    /// Persisted, so relaunching the app does not repeat every alert.
    private var delivered: [String: Date] {
        didSet { saveDelivered() }
    }
    private let repeatAfter: TimeInterval = 12 * 60 * 60

    /// Remaining-percent levels that alert, loudest last.
    private let thresholds: [Double] = [20, 10]
    /// Windows that went low, keyed "provider.window" -> the reset time of
    /// the period that went low. A new period that starts near full gets a
    /// "refilled" alert, so you know you are good to go again.
    private var wentLow: [String: Int] {
        didSet { UserDefaults.standard.set(wentLow, forKey: "alerts.wentLow") }
    }

    private init() {
        let raw = UserDefaults.standard.dictionary(forKey: "alerts.delivered") as? [String: Double] ?? [:]
        let cutoff = Date().addingTimeInterval(-8 * 24 * 60 * 60)
        delivered = raw.mapValues { Date(timeIntervalSince1970: $0) }.filter { $0.value > cutoff }
        wentLow = UserDefaults.standard.dictionary(forKey: "alerts.wentLow") as? [String: Int] ?? [:]
    }

    private func saveDelivered() {
        UserDefaults.standard.set(delivered.mapValues { $0.timeIntervalSince1970 },
                                  forKey: "alerts.delivered")
    }

    func prepare() {
        guard !checkedAuthorization else { return }
        checkedAuthorization = true
        // An ad-hoc signed bundle may not be allowed to register at all; that
        // is why post() keeps a Terminal-free fallback path.
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { granted, _ in
                Task { @MainActor in self.authorized = granted }
            }
    }

    /// Evaluate the snapshot and raise anything worth interrupting for.
    func evaluate(_ snapshot: Snapshot, autoSignIn: Bool, lowLimits: Bool = true) {
        if lowLimits { evaluateLimits(snapshot) }
        for provider in snapshot.providers {
            if provider.needsSignIn {
                post(key: "signin-\(provider.id)",
                     title: autoSignIn
                        ? "Signing you back in to \(provider.name)"
                        : "\(provider.name) needs you to sign in",
                     body: autoSignIn
                        ? "A sign-in opened in Terminal. Approve it in your browser."
                        : (provider.message ?? "Open AI Usage to sign back in."))
            } else if let message = provider.message {
                // The pre-expiry warning: still working, but not for long.
                post(key: "expiring-\(provider.id)",
                     title: "\(provider.name) sign-in expires soon",
                     body: message)
            }
        }
    }

    /// Low-budget and refilled alerts, per window. Only live numbers count:
    /// a stale or signed-out reading must not announce anything.
    private func evaluateLimits(_ snapshot: Snapshot) {
        for provider in snapshot.providers
        where provider.hasData && !provider.isStale && !provider.needsSignIn {
            for window in provider.windows where !window.hasRolledOver {
                let left = window.remainingPercent
                let slot = "\(provider.id).\(window.id)"
                let period = window.resetsAt ?? 0

                // Only the most urgent crossed level, once per window period.
                if let level = thresholds.last(where: { left <= $0 }) {
                    if wentLow[slot] != period { wentLow[slot] = period }
                    let reset = Format.reset(window)
                    post(key: "low\(Int(level))-\(slot)-\(period)",
                         title: "\(provider.name) \(window.label.lowercased()): \(Format.percent(left)) left",
                         body: level <= 10
                            ? "Almost out. It \(reset)."
                            : "Running low. It \(reset).",
                         loud: level <= 10)
                } else if let lowPeriod = wentLow[slot], lowPeriod != period, left >= 90 {
                    wentLow[slot] = nil
                    post(key: "refilled-\(slot)-\(period)",
                         title: "\(provider.name) is back to \(Format.percent(left))",
                         body: "Your \(window.label.lowercased()) limit reset. You're good to go.")
                }
            }
        }
    }

    /// Posts a sample alert, for checking that notifications reach you.
    func postTest() {
        post(key: "test-\(Date().timeIntervalSince1970)",
             title: "Claude 5-hour session: 9% left",
             body: "Almost out. It resets in 42m. (Test alert from AI Usage.)",
             loud: true)
    }

    func postCollectorStalled(age: TimeInterval) {
        let minutes = Int(age / 60)
        post(key: "collector-stalled",
             title: "AI Usage has stopped updating",
             body: "No new readings for \(minutes) minutes. Open the panel and hit Refresh.")
    }

    private func post(key: String, title: String, body: String, loud: Bool = false) {
        if let last = delivered[key], Date().timeIntervalSince(last) < repeatAfter { return }
        delivered[key] = Date()

        guard authorized else {
            postViaAppleScript(title: title, body: body, loud: loud)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if loud { content.sound = .default }
        let request = UNNotificationRequest(identifier: key, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            guard error != nil else { return }
            Task { @MainActor in self.postViaAppleScript(title: title, body: body, loud: loud) }
        }
    }

    /// Fallback that needs no notification entitlement at all.
    private func postViaAppleScript(title: String, body: String, loud: Bool = false) {
        let escape: (String) -> String = {
            $0.replacingOccurrences(of: "\\", with: "\\\\")
              .replacingOccurrences(of: "\"", with: "\\\"")
        }
        let script = "display notification \"\(escape(body))\" with title \"\(escape(title))\""
            + (loud ? " sound name \"Glass\"" : "")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
