import WidgetKit
import SwiftUI

struct KEntry: TimelineEntry {
    let date: Date
    let c: FCtx
}

struct KProvider: TimelineProvider {
    func placeholder(in context: Context) -> KEntry {
        var c = FCtx(); c.k = 1250; c.p = 80
        return KEntry(date: Date(), c: c)
    }
    func getSnapshot(in context: Context, completion: @escaping (KEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : KEntry(date: Date(), c: FCtx.load().forToday))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<KEntry>) -> Void) {
        let now = Date()
        let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(86400))
        let c = FCtx.load()
        var zero = c; zero.d = ""
        let entries = [KEntry(date: now, c: c.forToday), KEntry(date: midnight, c: zero.forToday)]
        completion(Timeline(entries: entries, policy: .after(midnight.addingTimeInterval(60))))
    }
}

struct KView: View {
    @Environment(\.widgetFamily) var family
    let e: KEntry
    var body: some View {
        let c = e.c
        let frac = min(1, Double(c.k) / Double(max(1, c.kt)))
        let left = c.left
        switch family {
        case .accessoryCircular:
            Gauge(value: frac) {
                Text("kcal")
            } currentValueLabel: {
                Text("\(left)").minimumScaleFactor(0.5)
            }
            .gaugeStyle(.accessoryCircular)
            .widgetAccentable()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text("Forma").font(.headline).widgetAccentable()
                Text(left >= 0 ? "\(left) kcal rimaste" : "\(-left) kcal oltre").font(.body)
                Text("P \(c.p)/\(c.pt) · C \(c.c) · G \(c.f)").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .accessoryInline:
            Text(left >= 0 ? "\(left) kcal rimaste" : "\(-left) kcal oltre")
        case .accessoryCorner:
            Text("\(left)")
                .widgetCurvesContent()
                .widgetLabel {
                    Gauge(value: frac) { Text("kcal") }
                }
        default:
            Text("\(left)")
        }
    }
}

struct FormaComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FormaKcal", provider: KProvider()) { e in
            KView(e: e).containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Calorie di oggi")
        .description("Le calorie che ti restano e le proteine di oggi.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

@main
struct FormaComplicationBundle: WidgetBundle {
    var body: some Widget { FormaComplication() }
}
