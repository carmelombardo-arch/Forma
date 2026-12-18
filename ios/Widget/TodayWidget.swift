import WidgetKit
import SwiftUI
import ActivityKit

private let lime = Color(red: 0.71, green: 0.95, blue: 0.23)
private let pink = Color(red: 0.98, green: 0.07, blue: 0.31)
private let cyan = Color(red: 0.12, green: 0.92, blue: 0.94)

struct TodayEntry: TimelineEntry {
    let date: Date
    let s: FormaShared.Snap
    var slot: Int { // 0 mattina, 1 giorno, 2 prima della palestra, 3 sera
        let h = Calendar.current.component(.hour, from: date)
        if h < 11 { return 0 }
        if h >= 20 { return 3 }
        if !s.tr.isEmpty && !s.done && h >= 15 { return 2 }
        return 1
    }
    var today: FormaShared.Snap {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        let shift = Calendar.current.component(.hour, from: date) < 4 ? -1 : 0
        let d = f.string(from: Calendar.current.date(byAdding: .day, value: shift, to: date) ?? date)
        var x = s; if x.d != d && !x.d.isEmpty { x.k = 0; x.p = 0; x.c = 0; x.f = 0; x.w = 0; x.done = false }
        return x
    }
}

struct TodayProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { var s = FormaShared.Snap(); s.k = 1250; s.p = 80; s.tr = "Petto e tricipiti"; return TodayEntry(date: Date(), s: s) }
    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) { completion(context.isPreview ? placeholder(in: context) : TodayEntry(date: Date(), s: FormaShared.load())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        let s = FormaShared.load(), now = Date(), cal = Calendar.current
        var dates = [now]
        for h in [4, 11, 15, 20] { if let d = cal.date(bySettingHour: h, minute: 0, second: 0, of: now), d > now { dates.append(d) } }
        if let tm = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)), let d = cal.date(bySettingHour: 4, minute: 1, second: 0, of: tm) { dates.append(d) }
        completion(Timeline(entries: dates.map { TodayEntry(date: $0, s: s) }, policy: .after(now.addingTimeInterval(3600))))
    }
}

private struct Ring: View {
    let v: Double, c: Color, w: CGFloat
    var body: some View { ZStack { Circle().stroke(c.opacity(0.22), lineWidth: w); Circle().trim(from: 0, to: min(1, max(0, v))).stroke(c, style: StrokeStyle(lineWidth: w, lineCap: .round)).rotationEffect(.degrees(-90)) } }
}

struct TodayView: View {
    @Environment(\.widgetFamily) var fam
    let e: TodayEntry
    var body: some View {
        let s = e.today, left = s.kt - s.k, pl = max(0, s.pt - s.p)
        switch fam {
        case .accessoryCircular:
            Gauge(value: min(1, Double(s.k) / Double(max(1, s.kt)))) { Text("kcal") } currentValueLabel: { Text("\(left)").minimumScaleFactor(0.5) }.gaugeStyle(.accessoryCircular)
        case .accessoryInline:
            Text(e.slot == 2 ? "Oggi: \(s.tr)" : "\(left) kcal · \(pl) g proteine")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(e.slot == 2 ? "Allenamento" : "Forma").font(.headline).widgetAccentable()
                Text(e.slot == 2 ? s.tr : "\(left) kcal rimaste").lineLimit(1)
                Text("Proteine \(s.p)/\(s.pt) g").font(.caption2).foregroundStyle(.secondary)
            }
        case .systemMedium:
            HStack(spacing: 14) {
                ZStack { Ring(v: Double(s.k) / Double(max(1, s.kt)), c: pink, w: 10).frame(width: 92, height: 92); Ring(v: Double(s.p) / Double(max(1, s.pt)), c: lime, w: 10).frame(width: 66, height: 66); Ring(v: Double(s.w) / Double(max(1, s.wt)), c: cyan, w: 10).frame(width: 40, height: 40) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(header(s)).font(.system(size: 12, weight: .bold)).foregroundColor(lime).textCase(.uppercase)
                    Text(main(s)).font(.system(size: 17, weight: .bold)).lineLimit(2).minimumScaleFactor(0.8)
                    Text(sub(s)).font(.system(size: 12)).foregroundColor(.secondary).lineLimit(3)
                }
                Spacer(minLength: 0)
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                Text(header(s)).font(.system(size: 11, weight: .bold)).foregroundColor(lime).textCase(.uppercase)
                if e.slot == 2 {
                    Image(systemName: "dumbbell.fill").font(.title2).foregroundColor(lime)
                    Text(s.tr).font(.system(size: 16, weight: .bold)).lineLimit(2)
                    Text("Tocca per iniziare").font(.caption2).foregroundColor(.secondary)
                } else {
                    Text("\(left)").font(.system(size: 34, weight: .heavy, design: .rounded)).minimumScaleFactor(0.6)
                    Text("kcal rimaste").font(.caption).foregroundColor(.secondary)
                    Text("Proteine \(s.p)/\(s.pt) g").font(.caption2).foregroundColor(lime)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    func header(_ s: FormaShared.Snap) -> String { ["Buongiorno", "Oggi", "Si va in palestra", "Chiusura della giornata"][e.slot] }
    func main(_ s: FormaShared.Snap) -> String {
        switch e.slot {
        case 0: return s.tr.isEmpty ? "Giorno di riposo" : "Oggi: \(s.tr)"
        case 2: return s.tr
        case 3: let pl = max(0, s.pt - s.p); return pl > 15 ? "Mancano \(pl) g di proteine" : "Macro quasi chiusi"
        default: return "\(s.kt - s.k) kcal rimaste"
        }
    }
    func sub(_ s: FormaShared.Snap) -> String {
        switch e.slot {
        case 0: return (s.rdy.map { "Forma di oggi: \($0)/100. " } ?? "") + "Pesati e fai il check-in del mattino."
        case 2: return "Tocca per aprire la scheda."
        case 3: let pl = max(0, s.pt - s.p); return pl > 15 ? (s.tip ?? "Yogurt greco o uno scoop di proteine chiudono la giornata.") : "Bella giornata. Domani si riparte."
        default: return "Proteine \(s.p)/\(s.pt) g · acqua \(String(format: "%.1f", Double(s.w) / 1000)) L"
        }
    }
}

struct FormaTodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FormaOggi", provider: TodayProvider()) { e in
            TodayView(e: e)
                .widgetURL(URL(string: e.slot == 2 ? "formaapp://train" : "formaapp://home"))
                .containerBackground(for: .widget) { Color(red: 0.06, green: 0.06, blue: 0.07) }
        }
        .configurationDisplayName("Forma · Oggi")
        .description("Calorie, proteine e allenamento: cambia durante la giornata.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct FormaDietActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FormaDietAttributes.self) { ctx in
            let s = ctx.state
            HStack(spacing: 12) {
                ZStack { Ring(v: Double(s.k) / Double(max(1, s.kt)), c: pink, w: 6).frame(width: 40, height: 40); Ring(v: Double(s.p) / Double(max(1, s.pt)), c: lime, w: 6).frame(width: 24, height: 24) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(s.kt - s.k) kcal rimaste · \(max(0, s.pt - s.p)) g proteine").font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                    if !s.line.isEmpty { Text(s.line).font(.system(size: 12)).foregroundColor(.white.opacity(0.7)).lineLimit(1) }
                }
                Spacer()
            }
            .padding(14)
            .activityBackgroundTint(Color.black.opacity(0.88))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text("\(ctx.state.kt - ctx.state.k) kcal").font(.system(size: 15, weight: .bold)) }
                DynamicIslandExpandedRegion(.trailing) { Text("\(max(0, ctx.state.pt - ctx.state.p)) g P").foregroundColor(lime) }
                DynamicIslandExpandedRegion(.bottom) { if !ctx.state.line.isEmpty { Text(ctx.state.line).font(.caption) } }
            } compactLeading: { Image(systemName: "flame.fill").foregroundColor(pink) } compactTrailing: { Text("\(ctx.state.kt - ctx.state.k)").foregroundColor(.white) } minimal: { Image(systemName: "flame.fill").foregroundColor(pink) }
        }
    }
}
