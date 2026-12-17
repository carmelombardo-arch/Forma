import SwiftUI
import WatchConnectivity
import HealthKit
import WidgetKit

let accent = Color(red: 0.71, green: 0.95, blue: 0.23)
let cyan = Color(red: 0.12, green: 0.92, blue: 0.94)
let pink = Color(red: 0.98, green: 0.07, blue: 0.31)
let MEALS = ["Colazione", "Pranzo", "Cena", "Spuntino"]

@main
struct FormaWatchApp: App {
    @StateObject private var store = Store.shared
    @StateObject private var wm = WorkoutManager.shared
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(store).environmentObject(wm)
        }
    }
}

// MARK: - Sincronizzazione con l'iPhone
@MainActor
final class Store: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = Store()
    @Published var ctx: FCtx = FCtx.load()

    override init() {
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    var today: FCtx { ctx.forToday }

    func apply(data: Data?) {
        guard let data, let c = try? JSONDecoder().decode(FCtx.self, from: data) else { return }
        if c.u >= ctx.u || c.d != ctx.d { set(c) }
    }
    func set(_ c: FCtx) {
        ctx = c
        c.save()
        WidgetCenter.shared.reloadAllTimelines()
    }
    func hello() {
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else { return }
        s.sendMessage(["t": "hello"], replyHandler: { r in
            let d = r["ctx"] as? Data
            Task { @MainActor in Store.shared.apply(data: d) }
        }, errorHandler: nil)
    }
    func send(_ e: [String: Any]) {
        var m = e
        m["id"] = UUID().uuidString
        m["d"] = FCtx.today()
        m["ts"] = Date().timeIntervalSince1970 * 1000
        let s = WCSession.default
        guard s.activationState == .activated else { return }
        if s.isReachable {
            s.sendMessage(m, replyHandler: nil) { _ in WCSession.default.transferUserInfo(m) }
        } else {
            s.transferUserInfo(m)
        }
    }

    func addMeal(meal: Int, kcal: Int, prot: Int) {
        var c = today
        c.k += kcal; c.p += prot; c.u = Date().timeIntervalSince1970 * 1000
        set(c)
        send(["t": "meal", "m": meal, "k": kcal, "p": prot, "n": "\(MEALS[meal]) da Apple Watch"])
    }
    func addWater(_ ml: Int) {
        var c = today
        c.w += ml; c.u = Date().timeIntervalSince1970 * 1000
        set(c)
        send(["t": "water", "ml": ml])
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let d = session.receivedApplicationContext["ctx"] as? Data
        Task { @MainActor in
            Store.shared.apply(data: d)
            Store.shared.hello()
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let d = applicationContext["ctx"] as? Data
        Task { @MainActor in Store.shared.apply(data: d) }
    }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable { Task { @MainActor in Store.shared.hello() } }
    }
}

// MARK: - Allenamento con battito
struct WKind: Identifiable, Hashable {
    let id: String
    let name: String
    let icon: String
    let type: HKWorkoutActivityType
    let outdoor: Bool
}
let KINDS: [WKind] = [
    WKind(id: "pesi", name: "Pesi", icon: "dumbbell.fill", type: .traditionalStrengthTraining, outdoor: false),
    WKind(id: "run", name: "Corsa", icon: "figure.run", type: .running, outdoor: true),
    WKind(id: "tread", name: "Tapis roulant", icon: "figure.run", type: .running, outdoor: false),
    WKind(id: "walk", name: "Camminata", icon: "figure.walk", type: .walking, outdoor: true),
    WKind(id: "bike", name: "Bici", icon: "figure.outdoor.cycle", type: .cycling, outdoor: true),
    WKind(id: "stat", name: "Cyclette", icon: "figure.indoor.cycle", type: .cycling, outdoor: false),
    WKind(id: "ell", name: "Ellittica", icon: "figure.elliptical", type: .elliptical, outdoor: false),
    WKind(id: "hiit", name: "HIIT", icon: "bolt.heart.fill", type: .highIntensityIntervalTraining, outdoor: false),
    WKind(id: "oth", name: "Altro", icon: "figure.mixed.cardio", type: .other, outdoor: false)
]

@MainActor
final class WorkoutManager: NSObject, ObservableObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    static let shared = WorkoutManager()
    let hs = HKHealthStore()
    var session: HKWorkoutSession?
    var builder: HKLiveWorkoutBuilder?
    @Published var kind: WKind?
    @Published var running = false
    @Published var paused = false
    @Published var hr: Double = 0
    @Published var kcal: Double = 0
    @Published var km: Double = 0
    @Published var summary: String?
    @Published var err: String?
    private var ending = false

    func elapsed() -> TimeInterval { builder?.elapsedTime ?? 0 }

    func start(_ k: WKind) async {
        err = nil; summary = nil
        guard HKHealthStore.isHealthDataAvailable() else { err = "Salute non disponibile"; return }
        let share: Set<HKSampleType> = [HKObjectType.workoutType(), HKQuantityType(.activeEnergyBurned), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceCycling)]
        let read: Set<HKObjectType> = [HKObjectType.workoutType(), HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceCycling)]
        do { try await hs.requestAuthorization(toShare: share, read: read) } catch { err = "Permesso di Salute negato"; return }
        let cfg = HKWorkoutConfiguration()
        cfg.activityType = k.type
        cfg.locationType = k.outdoor ? .outdoor : .indoor
        do {
            let s = try HKWorkoutSession(healthStore: hs, configuration: cfg)
            let b = s.associatedWorkoutBuilder()
            b.dataSource = HKLiveWorkoutDataSource(healthStore: hs, workoutConfiguration: cfg)
            s.delegate = self
            b.delegate = self
            session = s; builder = b; kind = k
            hr = 0; kcal = 0; km = 0; paused = false; ending = false
            let now = Date()
            s.startActivity(with: now)
            try await b.beginCollection(at: now)
            running = true
            WKInterfaceDevice.current().play(.start)
        } catch {
            err = "Non riesco ad avviare l'allenamento"
            session = nil; builder = nil
        }
    }
    func togglePause() {
        guard let s = session else { return }
        if paused { s.resume() } else { s.pause() }
    }
    func end() {
        guard !ending else { return }
        ending = true
        session?.end()
    }

    private func finish(at date: Date) async {
        guard let b = builder, let k = kind else { return }
        do {
            try await b.endCollection(at: date)
            _ = try await b.finishWorkout()
        } catch {}
        let dur = b.elapsedTime
        let avg = b.statistics(for: HKQuantityType(.heartRate))?.averageQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())) ?? 0
        let mins = max(1, Int((dur / 60).rounded()))
        Store.shared.send(["t": "workout", "k": k.id, "n": k.name, "m": mins, "kc": Int(kcal.rounded()), "hr": Int(avg.rounded()), "km": (km * 100).rounded() / 100])
        summary = "\(k.name): \(mins) min, \(Int(kcal.rounded())) kcal" + (avg > 0 ? ", battito medio \(Int(avg.rounded()))" : "")
        running = false; paused = false
        session = nil; builder = nil; ending = false
        WKInterfaceDevice.current().play(.success)
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            let m = WorkoutManager.shared
            switch toState {
            case .paused: m.paused = true
            case .running: m.paused = false
            case .ended: await m.finish(at: date)
            default: break
            }
        }
    }
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in WorkoutManager.shared.err = "Allenamento interrotto da watchOS" }
    }
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        var h: Double? = nil, e: Double? = nil, d: Double? = nil
        for t in collectedTypes {
            guard let q = t as? HKQuantityType, let st = workoutBuilder.statistics(for: q) else { continue }
            if q == HKQuantityType(.heartRate) {
                h = st.mostRecentQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
            } else if q == HKQuantityType(.activeEnergyBurned) {
                e = st.sumQuantity()?.doubleValue(for: .kilocalorie())
            } else if q == HKQuantityType(.distanceWalkingRunning) || q == HKQuantityType(.distanceCycling) {
                d = st.sumQuantity()?.doubleValue(for: .meterUnit(with: .kilo))
            }
        }
        Task { @MainActor in
            let m = WorkoutManager.shared
            if let h { m.hr = h }
            if let e { m.kcal = e }
            if let d { m.km = d }
        }
    }
}

// MARK: - Interfaccia
struct RootView: View {
    @EnvironmentObject var wm: WorkoutManager
    var body: some View {
        if wm.running {
            RunningView()
        } else {
            TabView {
                TodayView()
                AddView()
                WorkoutPickView()
            }
            .tabViewStyle(.verticalPage)
        }
    }
}

struct Ring: View {
    let value: Double
    let color: Color
    var width: CGFloat = 11
    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.18), lineWidth: width)
            Circle().trim(from: 0, to: min(1, max(0, value)))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

struct MacroBar: View {
    let label: String, v: Int, t: Int, color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("\(v)/\(t) g").font(.caption2.monospacedDigit())
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(color.opacity(0.18))
                    Capsule().fill(color).frame(width: g.size.width * min(1, CGFloat(v) / CGFloat(max(1, t))))
                }
            }.frame(height: 5)
        }
    }
}

struct TodayView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let c = store.today
        ScrollView {
            VStack(spacing: 10) {
                ZStack {
                    Ring(value: Double(c.k) / Double(max(1, c.kt)), color: c.k > c.kt ? pink : accent)
                    VStack(spacing: 0) {
                        Text("\(abs(c.left))").font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(c.left >= 0 ? "kcal rimaste" : "kcal oltre").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 118, height: 118)
                Text("\(c.k) di \(c.kt) kcal").font(.footnote).foregroundStyle(.secondary)
                MacroBar(label: "Proteine", v: c.p, t: c.pt, color: pink)
                MacroBar(label: "Carboidrati", v: c.c, t: c.ct, color: accent)
                MacroBar(label: "Grassi", v: c.f, t: c.ft, color: .orange)
                HStack {
                    Image(systemName: "drop.fill").foregroundStyle(cyan)
                    Text(String(format: "%.2f di %.1f L", Double(c.w) / 1000, Double(c.wt) / 1000)).font(.footnote.monospacedDigit())
                    Spacer()
                }
                if !c.tr.isEmpty {
                    HStack {
                        Image(systemName: c.done ? "checkmark.circle.fill" : "dumbbell.fill").foregroundStyle(c.done ? accent : .secondary)
                        Text(c.done ? "\(c.tr): fatto" : "Oggi: \(c.tr)").font(.footnote).lineLimit(2)
                        Spacer()
                    }
                }
                if store.ctx.u == 0 {
                    Text("Apri Forma sull'iPhone per collegare l'orologio.").font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("Oggi")
    }
}

struct AddView: View {
    @EnvironmentObject var store: Store
    @State private var meal = AddView.defaultMeal()
    @State private var kcal: Double = 300
    @State private var prot = 0
    @State private var done: String?

    static func defaultMeal() -> Int {
        let h = Calendar.current.component(.hour, from: Date())
        if h < 11 { return 0 }
        if h < 16 { return 1 }
        if h < 18 { return 3 }
        return 2
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Picker("Pasto", selection: $meal) {
                    ForEach(0..<MEALS.count, id: \.self) { Text(MEALS[$0]).tag($0) }
                }
                .frame(height: 44)
                VStack(spacing: 0) {
                    Text("\(Int(kcal))").font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(accent)
                    Text("kcal, gira la corona").font(.caption2).foregroundStyle(.secondary)
                }
                .focusable(true)
                .digitalCrownRotation($kcal, from: 0, through: 2500, by: 10, sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
                Stepper(value: $prot, in: 0...150, step: 5) {
                    Text("Proteine \(prot) g").font(.footnote)
                }
                Button {
                    let k = Int(kcal)
                    guard k > 0 else { return }
                    store.addMeal(meal: meal, kcal: k, prot: prot)
                    WKInterfaceDevice.current().play(.success)
                    done = "\(MEALS[meal]): +\(k) kcal"
                    prot = 0
                } label: { Label("Aggiungi", systemImage: "plus.circle.fill") }
                .tint(accent)
                Divider().padding(.vertical, 4)
                HStack {
                    Button { store.addWater(250); WKInterfaceDevice.current().play(.click); done = "+250 ml di acqua" } label: { Text("+250 ml") }
                    Button { store.addWater(500); WKInterfaceDevice.current().play(.click); done = "+500 ml di acqua" } label: { Text("+500 ml") }
                }
                .tint(cyan)
                if let done { Text(done).font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Aggiungi")
    }
}

struct WorkoutPickView: View {
    @EnvironmentObject var wm: WorkoutManager
    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                if let s = wm.summary {
                    Text(s).font(.footnote).foregroundStyle(accent).multilineTextAlignment(.center).padding(.bottom, 4)
                }
                if let e = wm.err {
                    Text(e).font(.footnote).foregroundStyle(pink).multilineTextAlignment(.center)
                }
                ForEach(KINDS) { k in
                    Button {
                        Task { await wm.start(k) }
                    } label: {
                        HStack {
                            Image(systemName: k.icon).foregroundStyle(accent).frame(width: 26)
                            Text(k.name)
                            Spacer()
                        }
                    }
                }
            }
        }
        .navigationTitle("Allenamento")
    }
}

struct RunningView: View {
    @EnvironmentObject var wm: WorkoutManager
    @State private var confirm = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let t = Int(wm.elapsed())
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text(wm.kind?.name ?? "Allenamento").font(.footnote).foregroundStyle(.secondary)
                    Text(String(format: "%d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60))
                        .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(accent)
                    HStack {
                        Image(systemName: "heart.fill").foregroundStyle(pink)
                        Text(wm.hr > 0 ? "\(Int(wm.hr)) bpm" : "-- bpm").font(.title3.monospacedDigit())
                    }
                    Text("\(Int(wm.kcal)) kcal attive").font(.title3.monospacedDigit())
                    if wm.km > 0 {
                        Text(String(format: "%.2f km", wm.km)).font(.title3.monospacedDigit())
                    }
                    HStack {
                        Button { wm.togglePause() } label: { Image(systemName: wm.paused ? "play.fill" : "pause.fill") }
                            .tint(.yellow)
                        Button { confirm = true } label: { Image(systemName: "xmark") }
                            .tint(pink)
                    }
                    .padding(.top, 6)
                }
            }
        }
        .confirmationDialog("Terminare l'allenamento?", isPresented: $confirm) {
            Button("Termina e salva", role: .destructive) { wm.end() }
            Button("Continua", role: .cancel) {}
        }
    }
}
