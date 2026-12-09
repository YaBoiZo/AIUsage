import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    let date: Date
    let snapshot: Snapshot?
}

struct UsageProvider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        // The widget gallery preview has no real data to show yet.
        let snapshot = context.isPreview ? Snapshot.placeholder : SnapshotLoader.load()
        completion(Entry(date: Date(), snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let entry = Entry(date: Date(), snapshot: SnapshotLoader.load())
        // The collector refreshes every 5 minutes; asking WidgetKit for more
        // than a 15-minute cadence just gets the budget throttled.
        let next = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

@main
struct AIUsageWidgetBundle: Widget {
    let kind = "AIUsageWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: UsageProvider()) { entry in
            AIUsageWidgetView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("AI Usage")
        .description("How much of each AI's rate limit you have used.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
