import SwiftUI
import WidgetKit

/// Container app for the widget extension. macOS requires a host app for a
/// widget to appear in the gallery; this window exists to be launched once and
/// to give somewhere to confirm the data path is wired up.
@main
struct AIUsageHostApp: App {
    var body: some Scene {
        WindowGroup("AI Usage") {
            HostView()
                .frame(width: 380, height: 300)
                .preferredColorScheme(.dark)
        }
        .windowResizability(.contentSize)
    }
}

struct HostView: View {
    @State private var snapshot: Snapshot? = SnapshotLoader.load()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("AI Usage")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.textHigh)

            Text("Add the widget from Notification Center → Edit Widgets, or by right-clicking the desktop.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.textMid)
                .fixedSize(horizontal: false, vertical: true)

            Divider().overlay(Color.white.opacity(0.08))

            if let snapshot, !snapshot.active.isEmpty {
                ForEach(snapshot.active) { provider in
                    HStack(spacing: 8) {
                        Circle().fill(provider.accentColor).frame(width: 6, height: 6)
                        Text(provider.name)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textHigh)
                        Spacer()
                        if provider.needsSignIn {
                            Text(provider.message ?? "sign in needed")
                                .font(.system(size: 10))
                                .foregroundStyle(Palette.danger)
                        } else {
                            Text("\(Format.percent(provider.remainingPercent)) left")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(Palette.textMid)
                        }
                    }
                }
                Text("Updated \(Format.age(snapshot.generatedAt))")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.textLow)
            } else {
                Text("No snapshot found yet.")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.textMid)
                Text("The collector mirrors data here every 5 minutes. Run Claude or Codex at least once.")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.textLow)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Button("Reload widget") {
                snapshot = SnapshotLoader.load()
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.bg)
    }
}
