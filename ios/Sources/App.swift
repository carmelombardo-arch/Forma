import UIKit
import WebKit
import HealthKit
import LocalAuthentication
import UserNotifications
import ActivityKit
import VisionKit
import BackgroundTasks
import AVFoundation
import Vision
import CoreLocation
import MapKit
import WatchConnectivity
import Speech
import WidgetKit
import AppIntents
#if canImport(FoundationModels)
import FoundationModels
#endif

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        _ = GymMonitor.shared
        _ = WatchHub.shared
        BGTaskScheduler.shared.register(forTaskWithIdentifier: BG.id, using: nil) { t in
            if let t = t as? BGAppRefreshTask { BG.run(t) } else { t.setTaskCompleted(success: false) }
        }
        return true
    }
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        c.delegateClass = SceneDelegate.self
        return c
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: ws)
        w.backgroundColor = UIColor(red: 0.059, green: 0.059, blue: 0.063, alpha: 1)
        w.rootViewController = WebVC()
        w.makeKeyAndVisible()
        window = w
        if let u = connectionOptions.urlContexts.first?.url, u.scheme == "formaapp" { UserDefaults.standard.set(u.host ?? "home", forKey: "openV") }
    }
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let u = URLContexts.first?.url, u.scheme == "formaapp" { F2Hub.shared.open(u.host ?? "home") }
    }
    func sceneDidEnterBackground(_ scene: UIScene) { BG.schedule() }
}

// Controllo dei messaggi della chat ad app chiusa (iOS decide quando eseguirlo)
enum BG {
    static let id = "com.carmelombardo.forma.refresh"
    static let host = "https://cgbjdahumafoyaxvferp.supabase.co"
    static let key = "sb_publishable_D8pG3ZlLDxmSguDDu-c0rw_GZGWzPPz"
    static let store = "formaSB"

    static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: id)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    static func run(_ task: BGAppRefreshTask) {
        schedule()
        let work = Task { await check(); task.setTaskCompleted(success: true) }
        task.expirationHandler = { work.cancel() }
    }

    static func req(_ path: String, method: String = "GET", body: [String: Any]? = nil, token: String?) async -> Any? {
        guard let url = URL(string: host + path) else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = 20
        r.setValue(key, forHTTPHeaderField: "apikey")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let t = token { r.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
        if let b = body { r.httpBody = try? JSONSerialization.data(withJSONObject: b) }
        guard let res = try? await URLSession.shared.data(for: r), let h = res.1 as? HTTPURLResponse, h.statusCode < 400 else { return nil }
        return try? JSONSerialization.jsonObject(with: res.0)
    }

    static func check() async {
        let d = UserDefaults.standard
        guard var s = d.dictionary(forKey: store), let uid = s["uid"] as? String,
              let groups = s["groups"] as? [String], !groups.isEmpty else { return }
        let now = Date().timeIntervalSince1970 * 1000
        if now > ((s["exp"] as? Double) ?? 0), let rt = s["rt"] as? String {
            guard let j = await req("/auth/v1/token?grant_type=refresh_token", method: "POST", body: ["refresh_token": rt], token: nil) as? [String: Any],
                  let at = j["access_token"] as? String else { return }
            s["at"] = at
            s["rt"] = (j["refresh_token"] as? String) ?? rt
            s["exp"] = (Date().timeIntervalSince1970 + ((j["expires_in"] as? Double) ?? 3600) - 60) * 1000
            s["changed"] = true
            d.set(s, forKey: store)
        }
        guard let at = s["at"] as? String else { return }
        let last = (s["last"] as? Int) ?? 0
        let path = "/rest/v1/messages?select=id,group_id,user_id,body&group_id=in.(\(groups.joined(separator: ",")))&id=gt.\(last)&user_id=neq.\(uid)&order=id&limit=10"
        guard let arr = await req(path, token: at) as? [[String: Any]], !arr.isEmpty else { return }
        let names = s["names"] as? [String: String] ?? [:]
        let gnames = s["gnames"] as? [String: String] ?? [:]
        var maxId = last
        for m in arr {
            let mid = (m["id"] as? Int) ?? 0
            maxId = max(maxId, mid)
            let c = UNMutableNotificationContent()
            c.title = names[(m["user_id"] as? String) ?? ""] ?? "Nuovo messaggio"
            if let g = gnames[(m["group_id"] as? String) ?? ""] { c.subtitle = g }
            c.body = (m["body"] as? String) ?? ""
            c.sound = .default
            c.threadIdentifier = (m["group_id"] as? String) ?? "chat"
            c.userInfo = ["group": (m["group_id"] as? String) ?? ""]
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "chat\(mid)", content: c, trigger: nil))
        }
        s["last"] = maxId
        d.set(s, forKey: store)
    }
}

// Ponte tra la pagina e il controllo in background: {a:'set', s}, {a:'get'}
final class BgBridge: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        let d = UserDefaults.standard
        var cur = d.dictionary(forKey: BG.store) ?? [:]
        if (b["a"] as? String) == "set", let n = b["s"] as? [String: Any] {
            if n["out"] as? Bool == true { d.removeObject(forKey: BG.store); replyHandler(["ok": true], nil); return }
            let keepLast = max((cur["last"] as? Int) ?? 0, (n["last"] as? NSNumber)?.intValue ?? 0)
            for (k, v) in n { cur[k] = v }
            cur["last"] = keepLast
            cur["changed"] = false
            d.set(cur, forKey: BG.store)
            BG.schedule()
            replyHandler(["ok": true], nil); return
        }
        var out: [String: Any] = ["s": cur]
        if let o = d.string(forKey: "formaOpen") { out["open"] = o; d.removeObject(forKey: "formaOpen") }
        if cur["changed"] as? Bool == true { cur["changed"] = false; d.set(cur, forKey: BG.store) }
        replyHandler(out, nil)
    }
}

// Aggiornamento della pagina da GitHub, senza Mac: {a:'check'} scarica, {a:'ok'} conferma l'avvio riuscito
final class UpdBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let src = URL(string: "https://raw.githubusercontent.com/carmelombardo-arch/Forma/main/index.html")!
    static var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("www-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("index.html")
    }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        if (b["a"] as? String) == "ok" { UserDefaults.standard.set(0, forKey: "cacheBoot"); replyHandler(["ok": true], nil); return }
        var r = URLRequest(url: UpdBridge.src, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        r.setValue("Forma", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: r) { data, resp, _ in
            var out: [String: Any] = ["updated": false]
            if let data = data, (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 100_000,
               let txt = String(data: data, encoding: .utf8), txt.contains("<title>Forma</title>"), txt.contains("const REL=") {
                let current = (try? Data(contentsOf: UpdBridge.cacheURL)) ?? (try? Data(contentsOf: Bundle.main.url(forResource: "www", withExtension: nil)!.appendingPathComponent("index.html")))
                if current != data {
                    do { try data.write(to: UpdBridge.cacheURL, options: .atomic); UserDefaults.standard.set(0, forKey: "cacheBoot"); out["updated"] = true } catch {}
                }
            }
            DispatchQueue.main.async { replyHandler(out, nil) }
        }.resume()
    }
}

// Serve i file dell'app da forma://app/ così localStorage ha un'origine stabile
final class SchemeHandler: NSObject, WKURLSchemeHandler {
    let base = Bundle.main.url(forResource: "www", withExtension: nil)!
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        var p = url.path
        if p.isEmpty || p == "/" { p = "/index.html" }
        if p.hasPrefix("/photo/") {
            let name = String(p.dropFirst(7)).replacingOccurrences(of: "/", with: "")
            guard let data = try? Data(contentsOf: PhotoStore.dir.appendingPathComponent(name)) else { task.didFailWithError(NSError(domain: "forma", code: 404)); return }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/jpeg", "Content-Length": "\(data.count)", "Cache-Control": "no-store"])!
            task.didReceive(resp); task.didReceive(data); task.didFinish(); return
        }
        var file = base.appendingPathComponent(String(p.dropFirst()))
        if p == "/index.html", FileManager.default.fileExists(atPath: UpdBridge.cacheURL.path) {
            let d = UserDefaults.standard, n = d.integer(forKey: "cacheBoot")
            if n >= 2 { try? FileManager.default.removeItem(at: UpdBridge.cacheURL); d.set(0, forKey: "cacheBoot") }
            else { d.set(n + 1, forKey: "cacheBoot"); file = UpdBridge.cacheURL }
        }
        guard let data = try? Data(contentsOf: file) else {
            task.didFailWithError(NSError(domain: "forma", code: 404)); return
        }
        let ext = file.pathExtension.lowercased()
        let mime = ["html": "text/html; charset=utf-8", "js": "text/javascript", "json": "application/json",
                    "png": "image/png", "css": "text/css", "svg": "image/svg+xml"][ext] ?? "application/octet-stream"
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": mime, "Content-Length": "\(data.count)"])!
        task.didReceive(resp); task.didReceive(data); task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// Ponte con Apple Salute: la pagina chiama window.webkit.messageHandlers.health.postMessage({a:'read',days:N})
// e riceve {txt} nel formato di forma-salute.txt (data;peso / data;;grasso / data;;;passi)
final class HealthBridge: NSObject, WKScriptMessageHandlerWithReply {
    let store = HKHealthStore()
    let fmt: DateFormatter = { let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let reply: ([String: Any]) -> Void = { r in DispatchQueue.main.async { replyHandler(r, nil) } }
        guard HKHealthStore.isHealthDataAvailable() else { reply(["err": "Salute non è disponibile su questo dispositivo"]); return }
        let body = message.body as? [String: Any] ?? [:]
        if (body["a"] as? String) == "wperm" {
            store.requestAuthorization(toShare: HealthBridge.shareTypes, read: nil) { ok, err in
                let st = self.store.authorizationStatus(for: HKObjectType.workoutType())
                reply(["ok": ok && st == .sharingAuthorized, "err": err?.localizedDescription ?? ""])
            }
            return
        }
        if (body["a"] as? String) == "write" {
            write((body["items"] as? [[String: Any]]) ?? [], reply)
            return
        }
        if (body["a"] as? String) == "vitals" {
            vitals(days: max(1, min(120, (body["days"] as? NSNumber)?.intValue ?? 30)), reply)
            return
        }
        let days = max(1, min(365, (body["days"] as? NSNumber)?.intValue ?? 30))
        guard let steps = HKObjectType.quantityType(forIdentifier: .stepCount),
              let mass = HKObjectType.quantityType(forIdentifier: .bodyMass),
              let fat = HKObjectType.quantityType(forIdentifier: .bodyFatPercentage) else { reply(["err": "tipi di dati non disponibili"]); return }
        store.requestAuthorization(toShare: nil, read: [steps, mass, fat]) { ok, err in
            if !ok { reply(["err": err?.localizedDescription ?? "accesso negato"]); return }
            self.collect(days: days, steps: steps, mass: mass, fat: fat) { lines in reply(["txt": lines.joined(separator: "\n")]) }
        }
    }

    // Forma 2.0: dati per l'adattività (sonno, HRV, battito a riposo, passi, calorie attive), un valore per giorno.
    func vitals(days: Int, _ reply: @escaping ([String: Any]) -> Void) {
        var read: Set<HKObjectType> = []
        let qids: [(String, HKQuantityTypeIdentifier, HKUnit, Bool)] = [
            ("hrv", .heartRateVariabilitySDNN, .secondUnit(with: .milli), false),
            ("rhr", .restingHeartRate, HKUnit.count().unitDivided(by: .minute()), false),
            ("steps", .stepCount, .count(), true),
            ("act", .activeEnergyBurned, .kilocalorie(), true),
            ("w", .bodyMass, .gramUnit(with: .kilo), false)]
        for q in qids { if let t = HKObjectType.quantityType(forIdentifier: q.1) { read.insert(t) } }
        guard let sleepT = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { reply(["err": "sonno non disponibile"]); return }
        read.insert(sleepT)
        store.requestAuthorization(toShare: nil, read: read) { ok, err in
            guard ok else { reply(["err": err?.localizedDescription ?? "accesso negato"]); return }
            let cal = Calendar.current
            let end = Date()
            let start = cal.startOfDay(for: cal.date(byAdding: .day, value: -days, to: end) ?? end)
            var out: [String: [String: Double]] = [:]
            let lock = NSLock()
            let group = DispatchGroup()
            func put(_ day: String, _ k: String, _ v: Double) { lock.lock(); out[day, default: [:]][k] = v; lock.unlock() }
            for q in qids {
                guard let t = HKObjectType.quantityType(forIdentifier: q.1) else { continue }
                let opt: HKStatisticsOptions = q.3 ? .cumulativeSum : .discreteAverage
                let query = HKStatisticsCollectionQuery(quantityType: t, quantitySamplePredicate: HKQuery.predicateForSamples(withStart: start, end: end), options: opt, anchorDate: start, intervalComponents: DateComponents(day: 1))
                group.enter()
                query.initialResultsHandler = { _, res, _ in
                    res?.enumerateStatistics(from: start, to: end) { st, _ in
                        let qty = q.3 ? st.sumQuantity() : st.averageQuantity()
                        if let v = qty?.doubleValue(for: q.2) { put(self.fmt.string(from: st.startDate), q.0, (v * 10).rounded() / 10) }
                    }
                    group.leave()
                }
                self.store.execute(query)
            }
            group.enter()
            let sq = HKSampleQuery(sampleType: sleepT, predicate: HKQuery.predicateForSamples(withStart: start.addingTimeInterval(-43200), end: end), limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
                var mins: [String: Double] = [:]
                for case let c as HKCategorySample in samples ?? [] {
                    let asleep: Bool
                    if #available(iOS 16.0, *) {
                        asleep = [HKCategoryValueSleepAnalysis.asleepCore.rawValue, HKCategoryValueSleepAnalysis.asleepDeep.rawValue, HKCategoryValueSleepAnalysis.asleepREM.rawValue, HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue].contains(c.value)
                    } else { asleep = c.value == HKCategoryValueSleepAnalysis.asleep.rawValue }
                    guard asleep else { continue }
                    // la notte conta per il giorno in cui ci si sveglia
                    let day = self.fmt.string(from: c.endDate)
                    mins[day, default: 0] += c.endDate.timeIntervalSince(c.startDate) / 60
                }
                for (d, m) in mins { put(d, "sleep", (m / 6).rounded() / 10) }
                group.leave()
            }
            self.store.execute(sq)
            group.notify(queue: .main) {
                let arr = out.keys.sorted().map { d -> [String: Any] in var r: [String: Any] = ["d": d]; for (k, v) in out[d]! { r[k] = v }; return r }
                reply(["days": arr])
            }
        }
    }

    static var shareTypes: Set<HKSampleType> {
        var s: Set<HKSampleType> = [HKObjectType.workoutType()]
        let ids: [HKQuantityTypeIdentifier] = [.bodyMass, .bodyFatPercentage, .dietaryEnergyConsumed, .dietaryProtein, .dietaryCarbohydrates, .dietaryFatTotal, .dietaryWater, .activeEnergyBurned]
        for i in ids { if let t = HKObjectType.quantityType(forIdentifier: i) { s.insert(t) } }
        return s
    }

    // Scrive in Salute senza doppioni: ogni voce ha un identificativo e una versione,
    // e Salute sostituisce la voce precedente con lo stesso identificativo.
    func write(_ items: [[String: Any]], _ reply: @escaping ([String: Any]) -> Void) {
        let group = DispatchGroup()
        var okN = 0, errN = 0
        let lock = NSLock()
        func mark(_ ok: Bool) { lock.lock(); if ok { okN += 1 } else { errN += 1 }; lock.unlock() }
        let units: [String: (HKQuantityTypeIdentifier, HKUnit)] = [
            "kcal": (.dietaryEnergyConsumed, .kilocalorie()), "prot": (.dietaryProtein, .gram()), "carb": (.dietaryCarbohydrates, .gram()),
            "fat": (.dietaryFatTotal, .gram()), "water": (.dietaryWater, .literUnit(with: .milli)), "weight": (.bodyMass, .gramUnit(with: .kilo)), "bf": (.bodyFatPercentage, .percent())]
        let acts: [String: HKWorkoutActivityType] = [
            "strength": .traditionalStrengthTraining, "run": .running, "tread": .running, "trail": .running, "walk": .walking, "incw": .walking, "hike": .hiking,
            "bike": .cycling, "mtb": .cycling, "stat": .cycling, "spin": .cycling, "ell": .elliptical, "row": .rowing, "stair": .stairClimbing, "ski": .crossCountrySkiing,
            "swim": .swimming, "rope": .jumpRope, "hiit": .highIntensityIntervalTraining, "circ": .mixedCardio, "box": .boxing, "dance": .cardioDance]
        for it in items {
            let id = (it["id"] as? String) ?? UUID().uuidString
            let ver = (it["ver"] as? NSNumber) ?? NSNumber(value: Int(Date().timeIntervalSince1970))
            let meta: [String: Any] = [HKMetadataKeySyncIdentifier: id, HKMetadataKeySyncVersion: ver, HKMetadataKeyWasUserEntered: true]
            let start = Date(timeIntervalSince1970: ((it["start"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970 * 1000) / 1000)
            let end = Date(timeIntervalSince1970: ((it["end"] as? NSNumber)?.doubleValue ?? start.timeIntervalSince1970 * 1000) / 1000)
            if (it["t"] as? String) == "w" {
                let conf = HKWorkoutConfiguration()
                conf.activityType = acts[(it["kind"] as? String) ?? "strength"] ?? .other
                let b = HKWorkoutBuilder(healthStore: store, configuration: conf, device: .local())
                group.enter()
                b.beginCollection(withStart: start) { ok, _ in
                    guard ok else { mark(false); group.leave(); return }
                    let kcal = (it["kcal"] as? NSNumber)?.doubleValue ?? 0
                    let finish = {
                        b.addMetadata(meta) { _, _ in
                            b.endCollection(withEnd: end) { _, _ in
                                b.finishWorkout { w, _ in mark(w != nil); group.leave() }
                            }
                        }
                    }
                    if kcal > 0, let t = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) {
                        let q = HKQuantitySample(type: t, quantity: HKQuantity(unit: .kilocalorie(), doubleValue: kcal), start: start, end: end)
                        b.add([q]) { _, _ in finish() }
                    } else { finish() }
                }
                continue
            }
            guard let k = it["k"] as? String, let pair = units[k], let t = HKObjectType.quantityType(forIdentifier: pair.0),
                  let v = (it["v"] as? NSNumber)?.doubleValue else { continue }
            let sample = HKQuantitySample(type: t, quantity: HKQuantity(unit: pair.1, doubleValue: v), start: start, end: max(end, start), metadata: meta)
            group.enter()
            store.save(sample) { ok, _ in mark(ok); group.leave() }
        }
        group.notify(queue: .global()) { reply(["ok": okN, "err": errN]) }
    }

    func collect(days: Int, steps: HKQuantityType, mass: HKQuantityType, fat: HKQuantityType, done: @escaping ([String]) -> Void) {
        let cal = Calendar.current
        let end = Date()
        let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: end))!
        let pred = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        var lines: [String] = []
        let lock = NSLock()
        let group = DispatchGroup()
        func add(_ l: [String]) { lock.lock(); lines += l; lock.unlock() }

        group.enter()
        let sq = HKStatisticsCollectionQuery(quantityType: steps, quantitySamplePredicate: pred, options: .cumulativeSum, anchorDate: start, intervalComponents: DateComponents(day: 1))
        sq.initialResultsHandler = { _, res, _ in
            var out: [String] = []
            res?.enumerateStatistics(from: start, to: end) { st, _ in
                if let q = st.sumQuantity() { out.append("\(self.fmt.string(from: st.startDate));;;\(Int(q.doubleValue(for: .count()).rounded()))") }
            }
            add(out); group.leave()
        }
        store.execute(sq)

        func lastPerDay(_ type: HKQuantityType, unit: HKUnit, line: @escaping (String, Double) -> String) {
            group.enter()
            let q = HKSampleQuery(sampleType: type, predicate: pred, limit: HKObjectQueryNoLimit, sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, samples, _ in
                var byDay: [String: Double] = [:]
                for s in (samples as? [HKQuantitySample]) ?? [] { byDay[self.fmt.string(from: s.startDate)] = s.quantity.doubleValue(for: unit) }
                add(byDay.keys.sorted().map { line($0, byDay[$0]!) }); group.leave()
            }
            store.execute(q)
        }
        lastPerDay(mass, unit: .gramUnit(with: .kilo)) { d, v in "\(d);\(String(format: "%.1f", v))" }
        lastPerDay(fat, unit: .percent()) { d, v in "\(d);;\(String(format: "%.3f", v))" }

        group.notify(queue: .global()) { done(lines.sorted()) }
    }
}

// Ponte Face ID / Touch ID: {a:'check'} -> {ok,type}; {a:'auth',reason} -> {ok}
final class BioBridge: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let body = message.body as? [String: Any] ?? [:]
        let ctx = LAContext()
        var err: NSError?
        let can = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
        let type = ctx.biometryType == .touchID ? "touchID" : "faceID"
        if (body["a"] as? String) == "check" {
            replyHandler(["ok": can, "type": type, "err": can ? "" : (err?.localizedDescription ?? "non disponibile")], nil); return
        }
        guard can else { replyHandler(["ok": false, "err": err?.localizedDescription ?? "non disponibile"], nil); return }
        ctx.localizedFallbackTitle = "Usa il PIN"
        ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: (body["reason"] as? String) ?? "Sblocca Forma") { ok, e in
            DispatchQueue.main.async { replyHandler(["ok": ok, "err": ok ? "" : (e?.localizedDescription ?? "")], nil) }
        }
    }
}

// Notifiche locali: perm, status, at (sec), daily (hour, min, weekday?), cancel (ids)
final class NotifyBridge: NSObject, WKScriptMessageHandlerWithReply, UNUserNotificationCenterDelegate {
    let c = UNUserNotificationCenter.current()
    override init() { super.init(); c.delegate = self }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let id = notification.request.identifier
        completionHandler(id == "rest" || id.hasPrefix("chat") ? [] : [.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if (response.notification.request.content.userInfo["open"] as? String) == "gym" {
            UserDefaults.standard.set("gym", forKey: "formaOpen")
            NotificationCenter.default.post(name: .formaLive, object: "open")
        } else if let g = response.notification.request.content.userInfo["group"] as? String, !g.isEmpty {
            UserDefaults.standard.set(g, forKey: "formaOpen")
            NotificationCenter.default.post(name: .formaLive, object: "open")
        }
        completionHandler()
    }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let done: ([String: Any]) -> Void = { r in DispatchQueue.main.async { replyHandler(r, nil) } }
        let b = message.body as? [String: Any] ?? [:]
        let a = b["a"] as? String ?? ""
        let id = b["id"] as? String ?? UUID().uuidString
        func content() -> UNMutableNotificationContent {
            let ct = UNMutableNotificationContent()
            ct.title = b["title"] as? String ?? "Forma"
            ct.body = b["body"] as? String ?? ""
            ct.sound = .default
            if #available(iOS 15.0, *), id == "rest" { ct.interruptionLevel = .timeSensitive }
            return ct
        }
        switch a {
        case "perm":
            c.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in done(["ok": ok]) }
        case "status":
            c.getNotificationSettings { s in
                done(["ok": s.authorizationStatus == .authorized || s.authorizationStatus == .provisional, "asked": s.authorizationStatus != .notDetermined])
            }
        case "at":
            let t = max(1, (b["sec"] as? NSNumber)?.doubleValue ?? 1)
            c.add(UNNotificationRequest(identifier: id, content: content(), trigger: UNTimeIntervalNotificationTrigger(timeInterval: t, repeats: false))) { e in done(["ok": e == nil]) }
        case "daily":
            var dc = DateComponents()
            dc.hour = (b["hour"] as? NSNumber)?.intValue ?? 9
            dc.minute = (b["min"] as? NSNumber)?.intValue ?? 0
            if let wd = (b["weekday"] as? NSNumber)?.intValue { dc.weekday = wd }
            c.add(UNNotificationRequest(identifier: id, content: content(), trigger: UNCalendarNotificationTrigger(dateMatching: dc, repeats: true))) { e in done(["ok": e == nil]) }
        case "expiry":
            // Data di scadenza del profilo di firma (7 giorni con l'Apple ID gratuito)
            var exp: Double = 0
            if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
               let d = try? Data(contentsOf: url),
               let txt = String(data: d, encoding: .isoLatin1),
               let r1 = txt.range(of: "<plist"), let r2 = txt.range(of: "</plist>"),
               let pd = String(txt[r1.lowerBound..<r2.upperBound]).data(using: .isoLatin1),
               let pl = try? PropertyListSerialization.propertyList(from: pd, format: nil) as? [String: Any],
               let e = pl["ExpirationDate"] as? Date {
                exp = e.timeIntervalSince1970 * 1000
            }
            done(["exp": exp])
        case "cancel":
            let ids = (b["ids"] as? [String]) ?? [id]
            c.removePendingNotificationRequests(withIdentifiers: ids)
            done(["ok": true])
        default:
            done(["ok": false])
        }
    }
}

// Vibrazioni: "light", "medium", "select", "success", "warning"
final class HapticBridge: NSObject, WKScriptMessageHandler {
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        let s = (message.body as? String) ?? "light"
        DispatchQueue.main.async {
            switch s {
            case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
            case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
            case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            case "select": UISelectionFeedbackGenerator().selectionChanged()
            default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }
}

// Live Activity dell'allenamento: {a:'set', title, ex, info, next, restEnd(ms), restSecs, done, total}, {a:'end'}, {a:'pending'}
final class LiveBridge: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        let a = b["a"] as? String ?? ""
        if a == "pending" {
            let p = UserDefaults.standard.stringArray(forKey: LiveAct.pendingKey) ?? []
            UserDefaults.standard.removeObject(forKey: LiveAct.pendingKey)
            replyHandler(["p": p], nil); return
        }
        guard #available(iOS 17.0, *) else { replyHandler(["ok": false, "err": "Serve iOS 17"], nil); return }
        Task { @MainActor in
            if a == "end" {
                for act in Activity<FormaWorkoutAttributes>.activities { await act.end(nil, dismissalPolicy: .immediate) }
                replyHandler(["ok": true], nil); return
            }
            let num: (String) -> Int = { (b[$0] as? NSNumber)?.intValue ?? 0 }
            var restEnd: Date? = nil
            if let ms = (b["restEnd"] as? NSNumber)?.doubleValue, ms > 0 { restEnd = Date(timeIntervalSince1970: ms / 1000) }
            let st = FormaWorkoutAttributes.ContentState(
                exercise: b["ex"] as? String ?? "Allenamento",
                setInfo: b["info"] as? String ?? "",
                next: b["next"] as? String ?? "",
                restEnd: restEnd,
                restSecs: max(5, num("restSecs")),
                done: num("done"),
                total: max(1, num("total")))
            if let act = Activity<FormaWorkoutAttributes>.activities.first {
                await act.update(ActivityContent(state: st, staleDate: nil))
                replyHandler(["ok": true], nil); return
            }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                replyHandler(["ok": false, "err": "Attività in tempo reale disattivate nelle Impostazioni"], nil); return
            }
            do {
                _ = try Activity.request(attributes: FormaWorkoutAttributes(title: b["title"] as? String ?? "Allenamento"),
                                         content: ActivityContent(state: st, staleDate: nil))
                replyHandler(["ok": true], nil)
            } catch {
                replyHandler(["ok": false, "err": error.localizedDescription], nil)
            }
        }
    }
}

// IA di Apple sul telefono: {a:'check'} -> {ok, why}; {a:'ask', p} -> {text} | {err}
final class AIBridge: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        let a = b["a"] as? String ?? ""
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            if a == "check" {
                switch model.availability {
                case .available: replyHandler(["ok": true], nil)
                case .unavailable(let r): replyHandler(["ok": false, "why": String(describing: r)], nil)
                @unknown default: replyHandler(["ok": false, "why": "sconosciuto"], nil)
                }
                return
            }
            guard case .available = model.availability else { replyHandler(["err": "IA di Apple non disponibile"], nil); return }
            let prompt = b["p"] as? String ?? ""
            Task {
                do {
                    let session = LanguageModelSession(instructions: "Rispondi sempre in italiano, in modo chiaro e conciso. Non sei un medico: per dolori o problemi di salute consiglia un professionista.")
                    let r = try await session.respond(to: prompt)
                    replyHandler(["text": r.content], nil)
                } catch {
                    replyHandler(["err": error.localizedDescription], nil)
                }
            }
            return
        }
        #endif
        replyHandler(["ok": false, "why": "richiede iOS 26 e Xcode 26"], nil)
    }
}

// Codice a barre: {a:'scan'} -> {code} | {cancel}; {a:'off', code} -> prodotto da Open Food Facts
final class ScanBridge: NSObject, WKScriptMessageHandlerWithReply, DataScannerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
    weak var vc: UIViewController?
    var pending: ((Any?, String?) -> Void)?
    weak var nav: UINavigationController?

    func finish(_ r: [String: Any]) {
        guard let h = pending else { return }
        pending = nil
        DispatchQueue.main.async { h(r, nil) }
    }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        let a = b["a"] as? String ?? ""
        if a == "off" { lookup(b["code"] as? String ?? "", replyHandler); return }
        guard DataScannerViewController.isSupported else { replyHandler(["err": "Scanner non supportato su questo iPhone"], nil); return }
        guard DataScannerViewController.isAvailable else { replyHandler(["err": "Consenti l'accesso alla fotocamera a Forma nelle Impostazioni"], nil); return }
        pending = replyHandler
        DispatchQueue.main.async {
            let sc = DataScannerViewController(recognizedDataTypes: [.barcode()], qualityLevel: .balanced, recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
            sc.delegate = self
            sc.title = "Inquadra il codice a barre"
            sc.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
                self?.nav?.dismiss(animated: true); self?.finish(["cancel": true])
            })
            let n = UINavigationController(rootViewController: sc)
            n.presentationController?.delegate = self
            self.nav = n
            self.vc?.present(n, animated: true) { try? sc.startScanning() }
        }
    }

    func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        for it in addedItems {
            if case .barcode(let bc) = it, let code = bc.payloadStringValue, !code.isEmpty {
                dataScanner.stopScanning()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                nav?.dismiss(animated: true)
                finish(["code": code]); return
            }
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish(["cancel": true]) }

    func lookup(_ code: String, _ reply: @escaping (Any?, String?) -> Void) {
        let clean = code.filter { $0.isNumber }
        guard !clean.isEmpty, let url = URL(string: "https://world.openfoodfacts.org/api/v2/product/\(clean).json?fields=product_name,product_name_it,brands,nutriments,serving_quantity") else {
            reply(["err": "Codice non valido"], nil); return
        }
        var req = URLRequest(url: url)
        req.setValue("Forma/1.0 (iOS; uso personale)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, _, err in
            var out: [String: Any] = ["code": clean]
            if let data = data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (j["status"] as? NSNumber)?.intValue == 1, let p = j["product"] as? [String: Any] {
                let n = p["nutriments"] as? [String: Any] ?? [:]
                func num(_ k: String) -> Double { (n[k] as? NSNumber)?.doubleValue ?? Double(n[k] as? String ?? "") ?? 0 }
                let name = (p["product_name_it"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (p["product_name"] as? String) ?? "Prodotto"
                out["ok"] = true
                out["n"] = name
                out["brand"] = p["brands"] as? String ?? ""
                var kcal = num("energy-kcal_100g")
                if kcal == 0 { kcal = num("energy_100g") / 4.184 }
                out["k"] = kcal
                out["p"] = num("proteins_100g")
                out["c"] = num("carbohydrates_100g")
                out["f"] = num("fat_100g")
                out["serv"] = (p["serving_quantity"] as? NSNumber)?.doubleValue ?? Double(p["serving_quantity"] as? String ?? "") ?? 0
            } else {
                out["ok"] = false
                out["err"] = err != nil ? "Connessione non disponibile" : "Prodotto non trovato"
            }
            DispatchQueue.main.async { reply(out, nil) }
        }.resume()
    }
}

// Rete per la sezione Amici: solo verso il progetto Supabase di Forma
final class NetBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let allowedHost = "cgbjdahumafoyaxvferp.supabase.co"
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        guard let s = b["url"] as? String, let url = URL(string: s), url.scheme == "https", url.host == NetBridge.allowedHost else {
            replyHandler(["status": 0, "body": "{\"message\":\"Indirizzo non consentito\"}"], nil); return
        }
        var req = URLRequest(url: url)
        req.httpMethod = (b["method"] as? String) ?? "GET"
        req.timeoutInterval = 20
        for (k, v) in (b["headers"] as? [String: String]) ?? [:] { req.setValue(v, forHTTPHeaderField: k) }
        if let body = b["body"] as? String { req.httpBody = body.data(using: .utf8) }
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? (err.map { "{\"message\":\"\($0.localizedDescription)\"}" } ?? "")
            DispatchQueue.main.async { replyHandler(["status": status, "body": text], nil) }
        }.resume()
    }
}

final class WebVC: UIViewController, WKUIDelegate, WKNavigationDelegate, WKDownloadDelegate {
    var web: WKWebView!
    let handler = SchemeHandler()
    let health = HealthBridge()
    let bio = BioBridge()
    let notify = NotifyBridge()
    let haptic = HapticBridge()
    let live = LiveBridge()
    let ai = AIBridge()
    let scan = ScanBridge()
    let net = NetBridge()
    let bgBridge = BgBridge()
    let upd = UpdBridge()
    let reps = RepBridge()
    let gym = GymBridge()
    let watch = WatchBridge()
    let photo = PhotoBridge()
    let voice = VoiceBridge()
    let f2 = F2Bridge()
    var dlURL: URL?
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        let bg = UIColor(red: 0.059, green: 0.059, blue: 0.063, alpha: 1)
        view.backgroundColor = bg
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(handler, forURLScheme: "forma")
        cfg.userContentController.addScriptMessageHandler(health, contentWorld: .page, name: "health")
        cfg.userContentController.addScriptMessageHandler(bio, contentWorld: .page, name: "bio")
        cfg.userContentController.addScriptMessageHandler(notify, contentWorld: .page, name: "notify")
        cfg.userContentController.addScriptMessageHandler(live, contentWorld: .page, name: "live")
        cfg.userContentController.add(haptic, name: "haptic")
        cfg.userContentController.addScriptMessageHandler(ai, contentWorld: .page, name: "ai")
        cfg.userContentController.addScriptMessageHandler(scan, contentWorld: .page, name: "scan")
        cfg.userContentController.addScriptMessageHandler(net, contentWorld: .page, name: "net")
        cfg.userContentController.addScriptMessageHandler(bgBridge, contentWorld: .page, name: "bg")
        cfg.userContentController.addScriptMessageHandler(upd, contentWorld: .page, name: "upd")
        cfg.userContentController.addScriptMessageHandler(reps, contentWorld: .page, name: "reps")
        cfg.userContentController.addScriptMessageHandler(gym, contentWorld: .page, name: "gym")
        cfg.userContentController.addScriptMessageHandler(watch, contentWorld: .page, name: "watch")
        cfg.userContentController.addScriptMessageHandler(photo, contentWorld: .page, name: "photo")
        cfg.userContentController.addScriptMessageHandler(voice, contentWorld: .page, name: "voice")
        cfg.userContentController.addScriptMessageHandler(f2, contentWorld: .page, name: "f2")
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        web = WKWebView(frame: view.bounds, configuration: cfg)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.isOpaque = false
        web.backgroundColor = bg
        web.scrollView.backgroundColor = bg
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.uiDelegate = self
        web.navigationDelegate = self
        view.addSubview(web)
        scan.vc = self
        reps.vc = self
        gym.vc = self
        WatchHub.shared.web = web
        photo.vc = self
        VoiceCoach.shared.web = web
        F2Hub.shared.web = web
        web.load(URLRequest(url: URL(string: "forma://app/index.html")!))
        NotificationCenter.default.addObserver(forName: .formaLive, object: nil, queue: .main) { [weak self] _ in
            self?.web.evaluateJavaScript("window.liveDrain&&liveDrain();window.bgAdopt&&bgAdopt()", completionHandler: nil)
        }
    }

    // Link esterni: aprili in Safari
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload { decisionHandler(.download); return }
        if let u = action.request.url, let s = u.scheme, ["http", "https", "mailto", "tel"].contains(s), action.navigationType == .linkActivated || action.targetFrame == nil {
            UIApplication.shared.open(u); decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    // Salvataggio dei file esportati (es. backup) con il foglio di condivisione
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(suggestedFilename)
        try? FileManager.default.removeItem(at: u)
        dlURL = u; completionHandler(u)
    }
    func downloadDidFinish(_ download: WKDownload) {
        guard let u = dlURL else { return }
        let a = UIActivityViewController(activityItems: [u], applicationActivities: nil)
        a.popoverPresentationController?.sourceView = view
        present(a, animated: true)
    }

    // alert, confirm e prompt del JavaScript
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Annulla", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(a, animated: true)
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        a.addAction(UIAlertAction(title: "Annulla", style: .cancel) { _ in completionHandler(nil) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(a.textFields?.first?.text) })
        present(a, animated: true)
    }
}

// MARK: - Coach del movimento: conta ripetizioni con la fotocamera
final class RepCoachVC: UIViewController, AVCaptureVideoDataOutputSampleBufferDelegate {
    let kind: String
    let exName: String
    var onDone: (([String: Any]) -> Void)?
    private let session = AVCaptureSession()
    private let preview = AVCaptureVideoPreviewLayer()
    private let bones = CAShapeLayer()
    private let joints = CAShapeLayer()
    private let countLbl = UILabel(), tipLbl = UILabel(), nameLbl = UILabel(), stateLbl = UILabel()
    private let q = DispatchQueue(label: "forma.pose")
    private let speech = AVSpeechSynthesizer()
    private var front = true
    private var frame = 0
    private var reps = 0
    private var down = false
    private var curMin: Double = 999, curMax: Double = 0
    private var depths: [Double] = []
    private var tipCount: [String: Int] = [:]
    private var lastTip = Date.distantPast
    private var lastSeen = Date.distantPast
    private let yellow = UIColor(red: 0.961, green: 0.812, blue: 0.290, alpha: 1)

    init(kind: String, name: String) { self.kind = kind; self.exName = name; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        preview.session = session
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        for l in [bones, joints] { l.fillColor = UIColor.clear.cgColor; view.layer.addSublayer(l) }
        bones.strokeColor = yellow.withAlphaComponent(0.85).cgColor
        bones.lineWidth = 4; bones.lineCap = .round
        joints.fillColor = UIColor.white.cgColor

        nameLbl.text = exName.uppercased()
        nameLbl.font = .systemFont(ofSize: 15, weight: .heavy); nameLbl.textColor = yellow
        countLbl.text = "0"
        countLbl.font = .monospacedDigitSystemFont(ofSize: 96, weight: .black); countLbl.textColor = .white
        countLbl.layer.shadowOpacity = 0.6; countLbl.layer.shadowRadius = 8; countLbl.layer.shadowOffset = .zero
        tipLbl.font = .systemFont(ofSize: 18, weight: .semibold); tipLbl.textColor = .white
        tipLbl.numberOfLines = 2; tipLbl.textAlignment = .center
        tipLbl.text = "Mettiti di lato, a figura intera"
        stateLbl.font = .systemFont(ofSize: 13, weight: .medium); stateLbl.textColor = UIColor.white.withAlphaComponent(0.7)
        stateLbl.text = "Cerco il corpo…"

        let done = pill("Fine", bg: yellow, fg: .black)
        done.addAction(UIAction { [weak self] _ in self?.finish() }, for: .touchUpInside)
        let flip = pill("Gira", bg: UIColor.white.withAlphaComponent(0.18), fg: .white)
        flip.addAction(UIAction { [weak self] _ in self?.flip() }, for: .touchUpInside)
        let reset = pill("Azzera", bg: UIColor.white.withAlphaComponent(0.18), fg: .white)
        reset.addAction(UIAction { [weak self] _ in self?.resetCount() }, for: .touchUpInside)

        let top = UIStackView(arrangedSubviews: [nameLbl, stateLbl]); top.axis = .vertical; top.alignment = .center; top.spacing = 4
        let row = UIStackView(arrangedSubviews: [reset, flip, done]); row.spacing = 10; row.distribution = .fillEqually
        let bottom = UIStackView(arrangedSubviews: [countLbl, tipLbl, row]); bottom.axis = .vertical; bottom.alignment = .center; bottom.spacing = 12
        row.widthAnchor.constraint(equalToConstant: 330).isActive = true
        let grad = UIView(); grad.backgroundColor = UIColor.black.withAlphaComponent(0.35); grad.layer.cornerRadius = 28
        for v in [grad, top, bottom] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            top.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottom.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            bottom.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            bottom.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            grad.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            grad.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            grad.topAnchor.constraint(equalTo: bottom.topAnchor, constant: -10),
            grad.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
        ])
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async {
                if ok { self.q.async { self.configure() } }
                else { self.tipLbl.text = "Consenti la fotocamera a Forma nelle Impostazioni" }
            }
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers, .mixWithOthers])
        UIApplication.shared.isIdleTimerDisabled = true
    }

    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview.frame = view.bounds; bones.frame = view.bounds; joints.frame = view.bounds }

    private func pill(_ t: String, bg: UIColor, fg: UIColor) -> UIButton {
        var c = UIButton.Configuration.filled()
        c.title = t; c.baseBackgroundColor = bg; c.baseForegroundColor = fg; c.cornerStyle = .capsule
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var a = $0; a.font = .systemFont(ofSize: 17, weight: .bold); return a }
        let b = UIButton(configuration: c); b.heightAnchor.constraint(equalToConstant: 52).isActive = true
        return b
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720
        session.inputs.forEach { session.removeInput($0) }
        if session.outputs.isEmpty {
            let out = AVCaptureVideoDataOutput()
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: q)
            if session.canAddOutput(out) { session.addOutput(out) }
        }
        if let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: front ? .front : .back),
           let inp = try? AVCaptureDeviceInput(device: dev), session.canAddInput(inp) { session.addInput(inp) }
        if let c = (session.outputs.first as? AVCaptureVideoDataOutput)?.connection(with: .video) {
            if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = front }
        }
        session.commitConfiguration()
        if !session.isRunning { session.startRunning() }
    }

    private func flip() { front.toggle(); q.async { self.configure() } }
    private func resetCount() { reps = 0; depths = []; tipCount = [:]; down = false; curMin = 999; curMax = 0; countLbl.text = "0" }

    private func say(_ t: String) {
        let u = AVSpeechUtterance(string: t)
        u.voice = AVSpeechSynthesisVoice(language: "it-IT"); u.rate = 0.52
        speech.speak(u)
    }

    private func tip(_ t: String) {
        tipCount[t, default: 0] += 1
        guard Date().timeIntervalSince(lastTip) > 4 else { return }
        lastTip = Date()
        DispatchQueue.main.async { self.tipLbl.text = t; UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        say(t)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frame += 1
        if frame % 2 != 0 { return }
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let req = VNDetectHumanBodyPoseRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up).perform([req])
        guard let obs = req.results?.first, let pts = try? obs.recognizedPoints(.all) else {
            if Date().timeIntervalSince(lastSeen) > 2 { DispatchQueue.main.async { self.stateLbl.text = "Cerco il corpo…"; self.bones.path = nil; self.joints.path = nil } }
            return
        }
        var p: [VNHumanBodyPoseObservation.JointName: CGPoint] = [:]
        for (k, v) in pts where v.confidence > 0.3 { p[k] = v.location }
        lastSeen = Date()
        let w = CGFloat(CVPixelBufferGetWidth(pb)), h = CGFloat(CVPixelBufferGetHeight(pb))
        DispatchQueue.main.async { self.draw(p, imgW: w, imgH: h) }
        evaluate(p)
    }

    private func toView(_ pt: CGPoint, imgW: CGFloat, imgH: CGFloat) -> CGPoint {
        let vb = view.bounds, s = max(vb.width / imgW, vb.height / imgH)
        let dw = imgW * s, dh = imgH * s
        return CGPoint(x: (vb.width - dw) / 2 + pt.x * dw, y: (vb.height - dh) / 2 + (1 - pt.y) * dh)
    }

    private func draw(_ p: [VNHumanBodyPoseObservation.JointName: CGPoint], imgW: CGFloat, imgH: CGFloat) {
        let pairs: [(VNHumanBodyPoseObservation.JointName, VNHumanBodyPoseObservation.JointName)] = [
            (.leftShoulder, .rightShoulder), (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist), (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
            (.leftShoulder, .leftHip), (.rightShoulder, .rightHip), (.leftHip, .rightHip), (.leftHip, .leftKnee), (.leftKnee, .leftAnkle), (.rightHip, .rightKnee), (.rightKnee, .rightAnkle), (.neck, .nose)]
        let b = UIBezierPath(), j = UIBezierPath()
        for (a, c) in pairs { if let pa = p[a], let pc = p[c] { b.move(to: toView(pa, imgW: imgW, imgH: imgH)); b.addLine(to: toView(pc, imgW: imgW, imgH: imgH)) } }
        for (_, v) in p { let q = toView(v, imgW: imgW, imgH: imgH); j.append(UIBezierPath(ovalIn: CGRect(x: q.x - 5, y: q.y - 5, width: 10, height: 10))) }
        bones.path = b.cgPath; joints.path = j.cgPath
        stateLbl.text = p.count > 8 ? "Ti vedo: \(reps) ripetizioni" : "Avvicinati o allontanati: ti vedo poco"
    }

    private func ang(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
        let v1 = CGVector(dx: a.x - b.x, dy: a.y - b.y), v2 = CGVector(dx: c.x - b.x, dy: c.y - b.y)
        let d = Double(v1.dx * v2.dx + v1.dy * v2.dy), n = Double(hypot(v1.dx, v1.dy) * hypot(v2.dx, v2.dy))
        guard n > 0 else { return 180 }
        return acos(max(-1, min(1, d / n))) * 180 / .pi
    }

    // Angolo del lato più visibile
    private func side(_ p: [VNHumanBodyPoseObservation.JointName: CGPoint], _ l: [VNHumanBodyPoseObservation.JointName], _ r: [VNHumanBodyPoseObservation.JointName]) -> Double? {
        let la = l.compactMap { p[$0] }, ra = r.compactMap { p[$0] }
        if la.count == 3 && ra.count == 3 { return min(ang(la[0], la[1], la[2]), ang(ra[0], ra[1], ra[2])) }
        if la.count == 3 { return ang(la[0], la[1], la[2]) }
        if ra.count == 3 { return ang(ra[0], ra[1], ra[2]) }
        return nil
    }

    private func torsoLean(_ p: [VNHumanBodyPoseObservation.JointName: CGPoint]) -> Double? {
        guard let s = p[.leftShoulder] ?? p[.rightShoulder], let h = p[.leftHip] ?? p[.rightHip] else { return nil }
        let dx = Double(s.x - h.x), dy = Double(s.y - h.y)
        return abs(atan2(dx, dy) * 180 / .pi)
    }

    private func evaluate(_ p: [VNHumanBodyPoseObservation.JointName: CGPoint]) {
        let knee = side(p, [.leftHip, .leftKnee, .leftAnkle], [.rightHip, .rightKnee, .rightAnkle])
        let elbow = side(p, [.leftShoulder, .leftElbow, .leftWrist], [.rightShoulder, .rightElbow, .rightWrist])
        var v: Double?
        var lowT = 0.0, highT = 0.0, invert = false
        switch kind {
        case "squat": v = knee; lowT = 110; highT = 160
        case "affondi": v = knee; lowT = 110; highT = 155
        case "piegamenti": v = elbow; lowT = 100; highT = 150
        case "curl": v = elbow; lowT = 60; highT = 140; invert = false
        case "press": v = elbow; lowT = 100; highT = 155
        default: v = knee; lowT = 110; highT = 160
        }
        _ = invert
        guard let a = v else { return }
        curMin = min(curMin, a); curMax = max(curMax, a)
        if !down && a < lowT { down = true; curMin = a; onBottom(p) }
        else if down && a > highT {
            down = false
            reps += 1
            depths.append(curMin)
            let n = reps
            DispatchQueue.main.async {
                self.countLbl.text = "\(n)"
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                if self.tipLbl.text == "Mettiti di lato, a figura intera" { self.tipLbl.text = "Ottimo ritmo" }
            }
            say("\(n)")
            checkDepth(curMin)
            curMin = 999; curMax = a
        }
        if kind == "piegamenti", let s = p[.leftShoulder] ?? p[.rightShoulder], let h = p[.leftHip] ?? p[.rightHip], let an = p[.leftAnkle] ?? p[.rightAnkle] ?? p[.leftKnee] ?? p[.rightKnee] {
            if ang(s, h, an) < 150 { tip("Tieni il corpo dritto, non abbassare i fianchi") }
        }
    }

    private func onBottom(_ p: [VNHumanBodyPoseObservation.JointName: CGPoint]) {
        if kind == "squat", let lean = torsoLean(p), lean > 55 { tip("Petto alto, busto meno inclinato") }
        if kind == "press", let w = p[.leftWrist] ?? p[.rightWrist], let s = p[.leftShoulder] ?? p[.rightShoulder], w.y < s.y - 0.08 { tip("Parti con le mani all'altezza delle spalle") }
    }

    private func checkDepth(_ m: Double) {
        switch kind {
        case "squat": if m > 95 { tip("Scendi di più: cosce almeno parallele") }
        case "affondi": if m > 100 { tip("Scendi di più, ginocchio dietro vicino a terra") }
        case "piegamenti": if m > 90 { tip("Scendi di più con il petto") }
        case "curl": if m > 50 { tip("Chiudi di più il braccio in alto") }
        case "press": if m > 90 { tip("Riporta i manubri fino alle spalle") }
        default: break
        }
    }

    private func finish() {
        session.stopRunning()
        UIApplication.shared.isIdleTimerDisabled = false
        let avg = depths.isEmpty ? 0 : depths.reduce(0, +) / Double(depths.count)
        let tips = tipCount.sorted { $0.value > $1.value }.prefix(3).map { $0.key }
        onDone?(["reps": reps, "avg": Int(avg.rounded()), "best": Int((depths.min() ?? 0).rounded()), "tips": tips])
        dismiss(animated: true)
    }
}

final class RepBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var vc: UIViewController?
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        let c = RepCoachVC(kind: b["kind"] as? String ?? "squat", name: b["name"] as? String ?? "Esercizio")
        c.modalPresentationStyle = .fullScreen
        var replied = false
        c.onDone = { r in if !replied { replied = true; replyHandler(r, nil) } }
        DispatchQueue.main.async { self.vc?.present(c, animated: true) }
    }
}

// MARK: - Check-in in palestra
final class GymMonitor: NSObject, CLLocationManagerDelegate {
    static let shared = GymMonitor()
    static let regionId = "forma-gym"
    let lm = CLLocationManager()
    var pending: ((CLLocation?, String?) -> Void)?
    override init() { super.init(); lm.delegate = self; lm.desiredAccuracy = kCLLocationAccuracyBest }

    var cfg: [String: Any] { UserDefaults.standard.dictionary(forKey: "formaGym") ?? [:] }
    static func today() -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date()) }

    func authName() -> String {
        switch lm.authorizationStatus {
        case .authorizedAlways: return "sempre"
        case .authorizedWhenInUse: return "uso"
        case .denied, .restricted: return "negata"
        default: return "mai"
        }
    }

    func here(_ done: @escaping (CLLocation?, String?) -> Void) {
        pending = done
        if lm.authorizationStatus == .notDetermined { lm.requestWhenInUseAuthorization() }
        else { lm.requestLocation() }
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        if pending != nil, m.authorizationStatus == .authorizedWhenInUse || m.authorizationStatus == .authorizedAlways { m.requestLocation() }
        else if pending != nil, m.authorizationStatus == .denied { pending?(nil, "Posizione negata: consentila in Impostazioni, App, Forma"); pending = nil }
    }
    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) { pending?(locs.last, nil); pending = nil }
    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) { pending?(nil, "Posizione non disponibile, riprova all'aperto"); pending = nil }

    func start(lat: Double, lon: Double, radius: Double) {
        for r in lm.monitoredRegions where r.identifier == GymMonitor.regionId { lm.stopMonitoring(for: r) }
        let reg = CLCircularRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lon), radius: min(max(radius, 100), 1000), identifier: GymMonitor.regionId)
        reg.notifyOnEntry = true; reg.notifyOnExit = true
        lm.startMonitoring(for: reg)
        if lm.authorizationStatus != .authorizedAlways { lm.requestAlwaysAuthorization() }
    }
    func stop() { for r in lm.monitoredRegions where r.identifier == GymMonitor.regionId { lm.stopMonitoring(for: r) } }

    private func notify(_ id: String, _ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default; c.userInfo = ["open": "gym"]
        if #available(iOS 15.0, *) { c.interruptionLevel = .timeSensitive }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    func locationManager(_ m: CLLocationManager, didEnterRegion region: CLRegion) {
        guard region.identifier == GymMonitor.regionId else { return }
        let d = UserDefaults.standard, t = GymMonitor.today()
        d.set(Date().timeIntervalSince1970, forKey: "formaGymIn")
        guard d.string(forKey: "formaGymNotified") != t else { return }
        d.set(t, forKey: "formaGymNotified")
        let wd = (Calendar.current.component(.weekday, from: Date()) + 5) % 7
        let plan = (cfg["plan"] as? [String: String]) ?? [:]
        let name = (cfg["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "palestra"
        if (cfg["last"] as? String) == t {
            notify("gymin", "Di nuovo in \(name)", "Oggi l'allenamento l'hai già fatto. Doppia seduta? Rispetto.")
        } else if let s = plan[String(wd)] {
            notify("gymin", "Sei in \(name) 💪", "Oggi tocca a \(s). Tocca per iniziare.")
        } else {
            notify("gymin", "Sei in \(name) 💪", "Oggi era riposo, ma visto che sei qui… tocca per allenarti.")
        }
    }

    func locationManager(_ m: CLLocationManager, didExitRegion region: CLRegion) {
        guard region.identifier == GymMonitor.regionId else { return }
        let d = UserDefaults.standard, t = GymMonitor.today()
        let since = Date().timeIntervalSince1970 - d.double(forKey: "formaGymIn")
        guard since > 20 * 60, (cfg["last"] as? String) != t, d.string(forKey: "formaGymOut") != t else { return }
        d.set(t, forKey: "formaGymOut")
        notify("gymout", "Hai finito?", "Segna l'allenamento in Forma prima che arrivi il Premio merda 💩")
    }
}

// {a:'here'} posizione attuale; {a:'set', lat, lon, r, name}; {a:'clear'}; {a:'plan', plan, last}; {a:'status'}
final class GymBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var vc: UIViewController?
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        let g = GymMonitor.shared, d = UserDefaults.standard
        var cfg = d.dictionary(forKey: "formaGym") ?? [:]
        switch b["a"] as? String ?? "" {
        case "pick":
            DispatchQueue.main.async {
                let p = GymPickerVC()
                p.onDone = { r in replyHandler(r, nil) }
                let n = UINavigationController(rootViewController: p)
                n.overrideUserInterfaceStyle = .dark
                n.isModalInPresentation = true
                self.vc?.present(n, animated: true)
            }
        case "here":
            g.here { loc, err in
                if let l = loc { replyHandler(["lat": l.coordinate.latitude, "lon": l.coordinate.longitude, "acc": l.horizontalAccuracy], nil) }
                else { replyHandler(["err": err ?? "Posizione non disponibile"], nil) }
            }
        case "set":
            let lat = (b["lat"] as? NSNumber)?.doubleValue ?? 0, lon = (b["lon"] as? NSNumber)?.doubleValue ?? 0, r = (b["r"] as? NSNumber)?.doubleValue ?? 150
            cfg["lat"] = lat; cfg["lon"] = lon; cfg["r"] = r; cfg["name"] = b["name"] as? String ?? ""
            d.set(cfg, forKey: "formaGym")
            g.start(lat: lat, lon: lon, radius: r)
            replyHandler(["ok": true, "auth": g.authName()], nil)
        case "clear":
            g.stop(); d.removeObject(forKey: "formaGym")
            replyHandler(["ok": true], nil)
        case "plan":
            if let p = b["plan"] as? [String: String] { cfg["plan"] = p }
            if let l = b["last"] as? String { cfg["last"] = l }
            if !cfg.isEmpty { d.set(cfg, forKey: "formaGym") }
            replyHandler(["ok": true], nil)
        default:
            let on = g.lm.monitoredRegions.contains { $0.identifier == GymMonitor.regionId }
            replyHandler(["auth": g.authName(), "on": on, "lat": cfg["lat"] ?? 0, "lon": cfg["lon"] ?? 0, "r": cfg["r"] ?? 0, "name": cfg["name"] ?? ""], nil)
        }
    }
}

// MARK: - Scelta della palestra dalla mappa
final class GymPickerVC: UIViewController, UISearchBarDelegate, UITableViewDataSource, UITableViewDelegate, MKMapViewDelegate {
    var onDone: (([String: Any]) -> Void)?
    private let map = MKMapView()
    private let search = UISearchBar()
    private let table = UITableView()
    private let nameField = UITextField()
    private let useBtn = UIButton(type: .system)
    private var results: [MKMapItem] = []
    private var chosen: CLLocationCoordinate2D?
    private let pin = MKPointAnnotation()
    private let yellow = UIColor(red: 0.961, green: 0.812, blue: 0.290, alpha: 1)
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.059, green: 0.059, blue: 0.063, alpha: 1)
        overrideUserInterfaceStyle = .dark
        title = "Scegli la palestra"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.close(["cancel": true]) })
        search.placeholder = "Cerca la palestra (es. nome e città)"
        search.delegate = self
        search.searchBarStyle = .minimal
        map.delegate = self
        map.showsUserLocation = true
        map.layer.cornerRadius = 18
        map.clipsToBounds = true
        map.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapMap(_:))))
        if let loc = GymMonitor.shared.lm.location {
            map.setRegion(MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 3000, longitudinalMeters: 3000), animated: false)
        }
        table.dataSource = self; table.delegate = self
        table.backgroundColor = .clear
        table.isHidden = true
        table.register(UITableViewCell.self, forCellReuseIdentifier: "c")
        nameField.placeholder = "Nome della palestra"
        nameField.borderStyle = .roundedRect
        nameField.clearButtonMode = .whileEditing
        var c = UIButton.Configuration.filled()
        c.title = "Usa questa palestra"; c.baseBackgroundColor = yellow; c.baseForegroundColor = .black; c.cornerStyle = .capsule
        useBtn.configuration = c
        useBtn.isEnabled = false
        useBtn.addAction(UIAction { [weak self] _ in self?.use() }, for: .touchUpInside)
        let hint = UILabel()
        hint.text = "Cerca per nome, scegli dall'elenco oppure tocca la mappa sul punto esatto."
        hint.font = .systemFont(ofSize: 13); hint.textColor = .secondaryLabel; hint.numberOfLines = 0
        for v in [search, map, table, nameField, useBtn, hint] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: g.topAnchor, constant: 4),
            search.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 8),
            search.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -8),
            map.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6),
            map.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            map.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            table.topAnchor.constraint(equalTo: map.topAnchor),
            table.leadingAnchor.constraint(equalTo: map.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: map.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: map.bottomAnchor),
            hint.topAnchor.constraint(equalTo: map.bottomAnchor, constant: 8),
            hint.leadingAnchor.constraint(equalTo: map.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: map.trailingAnchor),
            nameField.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 10),
            nameField.leadingAnchor.constraint(equalTo: map.leadingAnchor),
            nameField.trailingAnchor.constraint(equalTo: map.trailingAnchor),
            nameField.heightAnchor.constraint(equalToConstant: 44),
            useBtn.topAnchor.constraint(equalTo: nameField.bottomAnchor, constant: 12),
            useBtn.leadingAnchor.constraint(equalTo: map.leadingAnchor),
            useBtn.trailingAnchor.constraint(equalTo: map.trailingAnchor),
            useBtn.heightAnchor.constraint(equalToConstant: 52),
            useBtn.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -12),
        ])
    }

    func searchBarSearchButtonClicked(_ sb: UISearchBar) {
        sb.resignFirstResponder()
        guard let t = sb.text, !t.isEmpty else { return }
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = t
        r.region = map.region
        MKLocalSearch(request: r).start { [weak self] resp, _ in
            guard let self = self else { return }
            self.results = resp?.mapItems ?? []
            self.table.isHidden = self.results.isEmpty
            self.table.reloadData()
        }
    }
    func searchBar(_ sb: UISearchBar, textDidChange t: String) { if t.isEmpty { table.isHidden = true } }

    func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int { results.count }
    func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let it = results[ip.row]
        c.textLabel?.text = it.name
        c.detailTextLabel?.text = it.placemark.title
        c.detailTextLabel?.textColor = .secondaryLabel
        c.backgroundColor = UIColor(white: 0.12, alpha: 0.96)
        return c
    }
    func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        let it = results[ip.row]
        table.isHidden = true
        set(it.placemark.coordinate, name: it.name ?? "")
    }

    @objc private func tapMap(_ g: UITapGestureRecognizer) {
        guard table.isHidden else { return }
        let c = map.convert(g.location(in: map), toCoordinateFrom: map)
        set(c, name: nameField.text ?? "")
    }

    private func set(_ c: CLLocationCoordinate2D, name: String) {
        chosen = c
        pin.coordinate = c
        if map.annotations.contains(where: { $0 === pin }) == false { map.addAnnotation(pin) }
        map.setRegion(MKCoordinateRegion(center: c, latitudinalMeters: 600, longitudinalMeters: 600), animated: true)
        if !name.isEmpty { nameField.text = name }
        useBtn.isEnabled = true
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func mapView(_ m: MKMapView, viewFor a: MKAnnotation) -> MKAnnotationView? {
        guard a === pin else { return nil }
        let v = MKMarkerAnnotationView(annotation: a, reuseIdentifier: "gym")
        v.markerTintColor = yellow; v.glyphImage = UIImage(systemName: "dumbbell.fill"); v.glyphTintColor = .black
        return v
    }

    private func use() {
        guard let c = chosen else { return }
        let n = (nameField.text ?? "").trimmingCharacters(in: .whitespaces)
        close(["lat": c.latitude, "lon": c.longitude, "name": n.isEmpty ? "palestra" : n])
    }

    private func close(_ r: [String: Any]) {
        guard !finished else { return }
        finished = true
        onDone?(r)
        dismiss(animated: true)
    }
}


// MARK: - Apple Watch
final class WatchHub: NSObject, WCSessionDelegate {
    static let shared = WatchHub()
    weak var web: WKWebView?
    let qKey = "watchQueue", cKey = "watchCtx"
    override init() {
        super.init()
        if WCSession.isSupported() { WCSession.default.delegate = self; WCSession.default.activate() }
    }
    func push(_ data: Data) {
        UserDefaults.standard.set(data, forKey: cKey)
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        guard s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else { return }
        try? s.updateApplicationContext(["ctx": data])
    }
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated, let d = UserDefaults.standard.data(forKey: cKey) { DispatchQueue.main.async { self.push(d) } }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { WCSession.default.activate() }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { enqueue(message) }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        if (message["t"] as? String) == "hello" {
            var r: [String: Any] = ["ok": true]
            if let d = UserDefaults.standard.data(forKey: cKey) { r["ctx"] = d }
            replyHandler(r); return
        }
        enqueue(message); replyHandler(["ok": true])
    }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) { enqueue(userInfo) }
    func enqueue(_ m: [String: Any]) {
        DispatchQueue.main.async {
            let d = UserDefaults.standard
            var q = d.array(forKey: self.qKey) as? [[String: Any]] ?? []
            if let id = m["id"] as? String, q.contains(where: { ($0["id"] as? String) == id }) { return }
            q.append(m)
            if q.count > 200 { q.removeFirst(q.count - 200) }
            d.set(q, forKey: self.qKey)
            self.web?.evaluateJavaScript("window.watchIn&&watchIn()", completionHandler: nil)
        }
    }
}

final class WatchBridge: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        let hub = WatchHub.shared, d = UserDefaults.standard
        func status() -> [String: Any] {
            guard WCSession.isSupported() else { return ["sup": false] }
            let s = WCSession.default
            return ["sup": true, "act": s.activationState == .activated, "paired": s.isPaired, "inst": s.isWatchAppInstalled, "reach": s.isReachable]
        }
        switch b["a"] as? String ?? "" {
        case "ctx":
            if let c = b["c"] as? [String: Any], JSONSerialization.isValidJSONObject(c), let data = try? JSONSerialization.data(withJSONObject: c) { hub.push(data) }
            replyHandler(status(), nil)
        case "drain":
            let q = d.array(forKey: hub.qKey) ?? []
            d.set([[String: Any]](), forKey: hub.qKey)
            replyHandler(["q": q], nil)
        default:
            replyHandler(status(), nil)
        }
    }
}

// MARK: - Forma 2.0: foto dei progressi con il "fantasma"
enum PhotoStore {
    static var dir: URL = {
        var u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("photos", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        var rv = URLResourceValues(); rv.isExcludedFromBackup = true
        try? u.setResourceValues(rv)
        return u
    }()
    static func save(_ img: UIImage, id: String) -> Bool {
        let big = img.resizedTo(maxSide: 1440), th = img.resizedTo(maxSide: 360)
        guard let d1 = big.jpegData(compressionQuality: 0.85), let d2 = th.jpegData(compressionQuality: 0.75) else { return false }
        do { try d1.write(to: dir.appendingPathComponent(id + ".jpg"), options: .completeFileProtection); try d2.write(to: dir.appendingPathComponent(id + "_t.jpg"), options: .completeFileProtection); return true } catch { return false }
    }
    static func image(_ id: String) -> UIImage? { UIImage(contentsOfFile: dir.appendingPathComponent(id + ".jpg").path) }
    static func delete(_ id: String) { for s in [".jpg", "_t.jpg"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(id + s)) } }
}

extension UIImage {
    func resizedTo(maxSide: CGFloat) -> UIImage {
        let s = max(size.width, size.height); guard s > maxSide else { return self }
        let k = maxSide / s, ns = CGSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        return UIGraphicsImageRenderer(size: ns, format: f).image { _ in draw(in: CGRect(origin: .zero, size: ns)) }
    }
}

// Misure dalla sagoma: larghezze relative di spalle, vita e fianchi (sul telefono, con Vision)
enum Silhouette {
    static func measure(_ img: UIImage) -> [String: Any] {
        guard let cg = img.cgImage else { return ["q": 0] }
        let h = VNImageRequestHandler(cgImage: cg, orientation: img.cgOrientation)
        let pose = VNDetectHumanBodyPoseRequest()
        let seg = VNGeneratePersonSegmentationRequest(); seg.qualityLevel = .accurate; seg.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try? h.perform([pose, seg])
        guard let ob = pose.results?.first, let pts = try? ob.recognizedPoints(.all), let mask = seg.results?.first?.pixelBuffer else { return ["q": 0] }
        func p(_ k: VNHumanBodyPoseObservation.JointName) -> CGPoint? { guard let v = pts[k], v.confidence > 0.3 else { return nil }; return CGPoint(x: v.location.x, y: 1 - v.location.y) }
        guard let ls = p(.leftShoulder), let rs = p(.rightShoulder), let lh = p(.leftHip), let rh = p(.rightHip) else { return ["q": 0.1] }
        let nose = p(.nose) ?? p(.neck), la = p(.leftAnkle), ra = p(.rightAnkle)
        CVPixelBufferLockBaseAddress(mask, .readOnly); defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        let W = CVPixelBufferGetWidth(mask), H = CVPixelBufferGetHeight(mask), bpr = CVPixelBufferGetBytesPerRow(mask)
        guard let base = CVPixelBufferGetBaseAddress(mask)?.assumingMemoryBound(to: UInt8.self) else { return ["q": 0.1] }
        let cx = (ls.x + rs.x + lh.x + rh.x) / 4
        func width(atY yN: CGFloat) -> Double {
            let y = min(H - 1, max(0, Int(yN * CGFloat(H)))), c = min(W - 1, max(0, Int(cx * CGFloat(W))))
            let row = base + y * bpr
            guard row[c] > 127 else { return 0 }
            var l = c, r = c
            while l > 0 && row[l - 1] > 127 { l -= 1 }
            while r < W - 1 && row[r + 1] > 127 { r += 1 }
            return Double(r - l) / Double(W)
        }
        let shY = (ls.y + rs.y) / 2, hpY = (lh.y + rh.y) / 2
        var waist = 9.0
        for i in 0...12 { let y = shY + (hpY - shY) * (0.45 + 0.03 * CGFloat(i)); let w = width(atY: y); if w > 0 { waist = min(waist, w) } }
        var hips = 0.0
        for i in 0...8 { hips = max(hips, width(atY: hpY + 0.01 * CGFloat(i))) }
        let sh = width(atY: shY + 0.02)
        var height: Double = 0
        if let n = nose { let ay = [la, ra].compactMap { $0?.y }.max() ?? 0; if ay > n.y { height = Double(ay - n.y) * 1.08 } }
        let imgAR = Double(cg.width) / Double(cg.height)
        let conf = Double([ls, rs, lh, rh].count) / 4 * (height > 0.5 ? 1 : 0.6)
        guard height > 0.3, waist < 9 else { return ["q": conf * 0.5, "sh": sh, "hi": hips] }
        // larghezze normalizzate sull'altezza della persona nella foto
        let k = imgAR / height
        return ["q": (conf * 100).rounded() / 100, "sh": (sh * k * 1000).rounded() / 1000, "wa": (waist * k * 1000).rounded() / 1000, "hi": (hips * k * 1000).rounded() / 1000,
                "ht": (height * 1000).rounded() / 1000, "kp": [Double(ls.x), Double(ls.y), Double(rs.x), Double(rs.y), Double(lh.x), Double(lh.y), Double(rh.x), Double(rh.y), Double(nose?.y ?? 0)]]
    }
}

extension UIImage {
    var cgOrientation: CGImagePropertyOrientation {
        switch imageOrientation { case .up: return .up; case .down: return .down; case .left: return .left; case .right: return .right; case .upMirrored: return .upMirrored; case .downMirrored: return .downMirrored; case .leftMirrored: return .leftMirrored; case .rightMirrored: return .rightMirrored; @unknown default: return .up }
    }
    func normalizedUp() -> UIImage {
        if imageOrientation == .up { return self }
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in draw(in: CGRect(origin: .zero, size: size)) }
    }
}

final class PhotoCamVC: UIViewController, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate {
    var ghost: UIImage?
    var ghostKP: [Double] = []
    var pose = "front"
    var done: (([String: Any]) -> Void)?
    private let session = AVCaptureSession()
    private let photoOut = AVCapturePhotoOutput()
    private let videoOut = AVCaptureVideoDataOutput()
    private let q = DispatchQueue(label: "forma.cam")
    private var preview: AVCaptureVideoPreviewLayer!
    private let status = UILabel(), countL = UILabel(), ghostV = UIImageView()
    private var front = true, lastCheck = Date.distantPast, okSince: Date?, counting = false, captured = false
    private var timer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        preview = AVCaptureVideoPreviewLayer(session: session); preview.videoGravity = .resizeAspectFill; view.layer.addSublayer(preview)
        ghostV.image = ghost; ghostV.contentMode = .scaleAspectFill; ghostV.alpha = 0.33; ghostV.clipsToBounds = true; view.addSubview(ghostV)
        for l in [status, countL] { l.textAlignment = .center; l.textColor = .white; l.numberOfLines = 2; view.addSubview(l) }
        status.font = .systemFont(ofSize: 19, weight: .semibold); status.backgroundColor = UIColor.black.withAlphaComponent(0.45); status.layer.cornerRadius = 14; status.clipsToBounds = true
        countL.font = .systemFont(ofSize: 120, weight: .heavy); countL.textColor = UIColor(red: 0.71, green: 0.95, blue: 0.23, alpha: 1)
        status.text = ghost == nil ? "Mettiti a figura intera, a 2-3 metri" : "Allineati alla sagoma"
        let shot = UIButton(type: .system); shot.backgroundColor = .white; shot.layer.cornerRadius = 36; shot.addTarget(self, action: #selector(manual), for: .touchUpInside); shot.tag = 1; view.addSubview(shot)
        let x = UIButton(type: .system); x.setTitle("Annulla", for: .normal); x.setTitleColor(.white, for: .normal); x.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold); x.addTarget(self, action: #selector(cancel), for: .touchUpInside); x.tag = 2; view.addSubview(x)
        let sw = UIButton(type: .system); sw.setImage(UIImage(systemName: "arrow.triangle.2.circlepath.camera"), for: .normal); sw.tintColor = .white; sw.addTarget(self, action: #selector(flip), for: .touchUpInside); sw.tag = 3; view.addSubview(sw)
        configure()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview.frame = view.bounds; ghostV.frame = view.bounds
        let b = view.bounds, s = view.safeAreaInsets
        status.frame = CGRect(x: 20, y: s.top + 14, width: b.width - 40, height: 60)
        countL.frame = CGRect(x: 0, y: b.midY - 80, width: b.width, height: 160)
        view.viewWithTag(1)?.frame = CGRect(x: b.midX - 36, y: b.height - s.bottom - 100, width: 72, height: 72)
        view.viewWithTag(2)?.frame = CGRect(x: 16, y: b.height - s.bottom - 88, width: 100, height: 48)
        view.viewWithTag(3)?.frame = CGRect(x: b.width - 76, y: b.height - s.bottom - 88, width: 60, height: 48)
    }
    private func configure() {
        q.async {
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo
            self.session.inputs.forEach { self.session.removeInput($0) }
            if let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: self.front ? .front : .back), let inp = try? AVCaptureDeviceInput(device: dev), self.session.canAddInput(inp) { self.session.addInput(inp) }
            if !self.session.outputs.contains(self.photoOut), self.session.canAddOutput(self.photoOut) { self.session.addOutput(self.photoOut) }
            if !self.session.outputs.contains(self.videoOut), self.session.canAddOutput(self.videoOut) { self.videoOut.setSampleBufferDelegate(self, queue: self.q); self.session.addOutput(self.videoOut) }
            if let c = self.videoOut.connection(with: .video) { if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }; c.isVideoMirrored = self.front }
            if let c = self.photoOut.connection(with: .video) { if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }; c.isVideoMirrored = self.front }
            self.session.commitConfiguration()
            if !self.session.isRunning { self.session.startRunning() }
        }
    }
    @objc private func flip() { front.toggle(); configure() }
    @objc private func cancel() { timer?.invalidate(); q.async { self.session.stopRunning() }; dismiss(animated: true) { self.done?(["cancel": true]) } }
    @objc private func manual() { startCount(3) }
    private func say(_ t: String) { DispatchQueue.main.async { self.status.text = t } }
    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !counting, !captured, Date().timeIntervalSince(lastCheck) > 0.35, let px = CMSampleBufferGetImageBuffer(sb) else { return }
        lastCheck = Date()
        let r = VNDetectHumanBodyPoseRequest()
        try? VNImageRequestHandler(cvPixelBuffer: px, orientation: .up).perform([r])
        guard let ob = r.results?.first, let pts = try? ob.recognizedPoints(.all) else { okSince = nil; say(ghost == nil ? "Mettiti a figura intera, a 2-3 metri" : "Non ti vedo: entra nell'inquadratura"); return }
        func p(_ k: VNHumanBodyPoseObservation.JointName) -> CGPoint? { guard let v = pts[k], v.confidence > 0.3 else { return nil }; return CGPoint(x: v.location.x, y: 1 - v.location.y) }
        guard let ls = p(.leftShoulder), let rs = p(.rightShoulder), let lh = p(.leftHip), let rh = p(.rightHip) else { okSince = nil; say("Fatti vedere bene, spalle e fianchi"); return }
        let feet = p(.leftAnkle) ?? p(.rightAnkle)
        if feet == nil { okSince = nil; say("Allontanati: devo vedere anche i piedi"); return }
        var msg = "Perfetto, resta fermo"
        if ghostKP.count >= 8 {
            let cx = (ls.x + rs.x + lh.x + rh.x) / 4, gx = CGFloat((ghostKP[0] + ghostKP[2] + ghostKP[4] + ghostKP[6]) / 4)
            let sw = hypot(ls.x - rs.x, ls.y - rs.y), gsw = CGFloat(hypot(ghostKP[0] - ghostKP[2], ghostKP[1] - ghostKP[3]))
            let tor = abs(((lh.y + rh.y) - (ls.y + rs.y)) / 2), gtor = CGFloat(abs((ghostKP[5] + ghostKP[7] - ghostKP[1] - ghostKP[3]) / 2))
            if gtor > 0, tor < gtor * 0.92 { msg = "Avvicinati un po'" } else if gtor > 0, tor > gtor * 1.08 { msg = "Allontanati un po'" }
            else if gx - cx > 0.05 { msg = "Spostati a sinistra" } else if cx - gx > 0.05 { msg = "Spostati a destra" }
            else if gsw > 0, abs(sw - gsw) / gsw > 0.15 { msg = pose == "side" ? "Girati di lato come nella sagoma" : "Mettiti dritto, di fronte" }
        }
        say(msg)
        if msg.hasPrefix("Perfetto") { if okSince == nil { okSince = Date() } else if Date().timeIntervalSince(okSince!) > 0.8 { DispatchQueue.main.async { self.startCount(3) } } } else { okSince = nil }
    }
    private func startCount(_ n: Int) {
        guard !counting else { return }
        counting = true; var k = n; countL.text = "\(k)"
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            k -= 1
            if k <= 0 { t.invalidate(); self.countL.text = ""; self.captured = true; self.photoOut.capturePhoto(with: AVCapturePhotoSettings(), delegate: self) }
            else { self.countL.text = "\(k)"; UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let data = photo.fileDataRepresentation(), let img0 = UIImage(data: data) else { captured = false; counting = false; return }
        let img = img0.normalizedUp()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        say("Analizzo la sagoma…")
        DispatchQueue.global(qos: .userInitiated).async {
            let id = "ph" + String(Int(Date().timeIntervalSince1970))
            let ok = PhotoStore.save(img, id: id)
            var m = Silhouette.measure(img)
            m["id"] = id
            if !ok { m = ["err": "Non riesco a salvare la foto"] }
            DispatchQueue.main.async {
                self.q.async { self.session.stopRunning() }
                self.dismiss(animated: true) { self.done?(m) }
            }
        }
    }
}

final class PhotoBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var vc: UIViewController?
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        switch b["a"] as? String ?? "" {
        case "cap":
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    guard ok, let host = self.vc else { replyHandler(["err": "Serve il permesso della fotocamera (Impostazioni > Forma)"], nil); return }
                    let c = PhotoCamVC()
                    c.pose = b["pose"] as? String ?? "front"
                    if let g = b["ghost"] as? String, let im = PhotoStore.image(g) { c.ghost = im }
                    c.ghostKP = (b["kp"] as? [NSNumber])?.map { $0.doubleValue } ?? []
                    c.modalPresentationStyle = .fullScreen
                    c.done = { r in replyHandler(r, nil) }
                    host.present(c, animated: true)
                }
            }
        case "del":
            if let id = b["id"] as? String { PhotoStore.delete(id) }
            replyHandler(["ok": true], nil)
        case "lapse":
            let ids = (b["ids"] as? [String]) ?? []
            Timelapse.make(ids) { url in
                DispatchQueue.main.async {
                    guard let url, let host = self.vc else { replyHandler(["err": "Servono almeno 2 foto"], nil); return }
                    let av = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                    av.popoverPresentationController?.sourceView = host.view
                    host.present(av, animated: true)
                    replyHandler(["ok": true], nil)
                }
            }
        default: replyHandler(["err": "azione sconosciuta"], nil)
        }
    }
}

enum Timelapse {
    static func make(_ ids: [String], _ done: @escaping (URL?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let imgs = ids.compactMap { PhotoStore.image($0) }
            guard imgs.count >= 2 else { done(nil); return }
            let size = CGSize(width: 1080, height: 1440)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Forma-progressi.mp4")
            try? FileManager.default.removeItem(at: url)
            guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { done(nil); return }
            let inp = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height])
            let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: inp, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height])
            w.add(inp); w.startWriting(); w.startSession(atSourceTime: .zero)
            let fps: Int32 = 30, per = 14
            var frame: Int64 = 0
            for im in imgs + [imgs.last!] {
                guard let pool = ad.pixelBufferPool else { break }
                var pb: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
                guard let px = pb else { continue }
                CVPixelBufferLockBaseAddress(px, [])
                if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(px), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(px), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue), let cg = im.cgImage {
                    ctx.setFillColor(UIColor.black.cgColor); ctx.fill(CGRect(origin: .zero, size: size))
                    let s = max(size.width / CGFloat(cg.width), size.height / CGFloat(cg.height)), dw = CGFloat(cg.width) * s, dh = CGFloat(cg.height) * s
                    ctx.draw(cg, in: CGRect(x: (size.width - dw) / 2, y: (size.height - dh) / 2, width: dw, height: dh))
                }
                CVPixelBufferUnlockBaseAddress(px, [])
                for _ in 0..<per {
                    while !inp.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.01) }
                    ad.append(px, withPresentationTime: CMTime(value: frame, timescale: fps)); frame += 1
                }
            }
            inp.markAsFinished()
            w.finishWriting { done(w.status == .completed ? url : nil) }
        }
    }
}

// MARK: - Forma 2.0: coach vocale in cuffia (voce Luca, musica che si abbassa, ascolto a fine serie)
final class VoiceCoach: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = VoiceCoach()
    weak var web: WKWebView?
    let synth = AVSpeechSynthesizer()
    var on = false, listen = true
    var plan: [[String: Any]] = []     // serie in arrivo: {ex, info, rest, say}
    var idx = 0
    var restEnd: Date?
    var timers: [Timer] = []
    var silent: AVAudioPlayer?
    let engine = AVAudioEngine()
    var task: SFSpeechRecognitionTask?
    var req: SFSpeechAudioBufferRecognitionRequest?
    let rec = SFSpeechRecognizer(locale: Locale(identifier: "it-IT"))
    let qKey = "voiceQueue"
    var nudged = false

    override init() {
        super.init()
        synth.delegate = self
        NotificationCenter.default.addObserver(forName: .formaLive, object: nil, queue: .main) { [weak self] n in
            guard let self, self.on, let a = n.object as? String else { return }
            if a == "done" { self.setDone(fromLock: true) } else if a == "mic" { self.command() }
        }
    }
    static func voice() -> AVSpeechSynthesisVoice? {
        let it = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("it") }
        let luca = it.filter { $0.name.lowercased().contains("luca") }.sorted { $0.quality.rawValue > $1.quality.rawValue }
        if let v = luca.first { return v }
        return it.sorted { $0.quality.rawValue > $1.quality.rawValue }.first ?? AVSpeechSynthesisVoice(language: "it-IT")
    }
    static func voiceInfo() -> [String: Any] {
        let v = voice()
        let q = v.map { $0.quality == .premium ? "premium" : $0.quality == .enhanced ? "avanzata" : "base" } ?? "nessuna"
        return ["name": v?.name ?? "", "q": q, "luca": (v?.name.lowercased().contains("luca") ?? false)]
    }
    func session(record: Bool) {
        let s = AVAudioSession.sharedInstance()
        if record { try? s.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]) }
        else { try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers]) }
        try? s.setActive(true)
    }
    func relax() {
        // musica di nuovo a volume pieno; resta solo il silenzio che tiene viva l'app durante l'allenamento
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true, options: [])
    }
    func keepAlive(_ v: Bool) {
        if v {
            guard silent == nil else { return }
            var d = Data(); let sr = 8000, n = sr
            func u32(_ x: UInt32) { var y = x.littleEndian; d.append(Data(bytes: &y, count: 4)) }
            func u16(_ x: UInt16) { var y = x.littleEndian; d.append(Data(bytes: &y, count: 2)) }
            d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + n * 2)); d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(UInt32(sr)); u32(UInt32(sr * 2)); u16(2); u16(16); d.append("data".data(using: .ascii)!); u32(UInt32(n * 2)); d.append(Data(count: n * 2))
            relax()
            silent = try? AVAudioPlayer(data: d); silent?.numberOfLoops = -1; silent?.volume = 0; silent?.play()
        } else { silent?.stop(); silent = nil; try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
    func say(_ t: String, then: (() -> Void)? = nil) {
        guard !t.isEmpty else { then?(); return }
        session(record: false)
        let u = AVSpeechUtterance(string: t); u.voice = VoiceCoach.voice(); u.rate = 0.52; u.pitchMultiplier = 0.98; u.postUtteranceDelay = 0.05
        after = then
        synth.speak(u)
    }
    private var after: (() -> Void)?
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        if !s.isSpeaking { let a = after; after = nil; if let a { a() } else if on { relax() } else { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) } }
    }
    func clearTimers() { timers.forEach { $0.invalidate() }; timers = [] }
    func at(_ d: Date, _ f: @escaping () -> Void) { let t = Timer(fire: d, interval: 0, repeats: false) { _ in f() }; RunLoop.main.add(t, forMode: .common); timers.append(t) }
    func current() -> [String: Any]? { idx < plan.count ? plan[idx] : nil }
    func setDone(fromLock: Bool) {
        guard on else { return }
        let cur = current()
        let rest = (cur?["rest"] as? NSNumber)?.intValue ?? 90
        idx += 1
        let nxt = current()
        clearTimers(); nudged = false
        restEnd = Date().addingTimeInterval(TimeInterval(rest))
        let left = plan.count - idx
        if nxt == nil { say("Ultima serie fatta. Grande! Chiudi l'allenamento quando vuoi."); return }
        let ask = listen && (cur?["kg"] != nil)
        let msg = (left == 1 ? "Manca l'ultima serie. " : "") + "Recupero \(rest >= 90 && rest % 60 == 0 ? "\(rest / 60) minuti" : "\(rest) secondi")."
        say(ask ? "Fatto. Quante ripetizioni e che peso?" : msg) {
            if ask { self.hear(seconds: 6) { txt in
                if let txt, !txt.isEmpty { self.enqueue(["k": "set", "t": txt, "i": self.idx - 1]) ; self.say("Segnato. " + msg) } else { self.say(msg) }
            } } else { self.relax() }
        }
        if let end = restEnd {
            if rest > 25 { at(end.addingTimeInterval(-10)) { self.say("Dieci secondi. Preparati.") } }
            at(end) { self.say("Vai! " + ((nxt?["say"] as? String) ?? "")) }
            at(end.addingTimeInterval(75)) { if !self.nudged { self.nudged = true; self.say(["Il recupero è finito da un pezzo. Alzati!", "Dai, che il bilanciere non si solleva da solo.", "Vatti ad allenare, crastone!"].randomElement()!) } }
        }
    }
    func command() {
        guard on else { return }
        say("Dimmi.") { self.hear(seconds: 5) { txt in
            let t = (txt ?? "").lowercased()
            if t.contains("quanto manca") || t.contains("quante serie") { self.say("Ti mancano \(max(0, self.plan.count - self.idx)) serie.") }
            else if t.contains("fatto") || t.contains("finit") { self.enqueue(["k": "set", "t": t, "i": self.idx]); LiveActHook.done() }
            else if !t.isEmpty { self.enqueue(["k": "cmd", "t": t]); self.say("Ricevuto. Lo sistemo appena guardi il telefono.") }
            else { self.say("Non ho capito, riprova.") }
        } }
    }
    func enqueue(_ m: [String: Any]) {
        var q = UserDefaults.standard.array(forKey: qKey) as? [[String: Any]] ?? []
        var x = m; x["ts"] = Date().timeIntervalSince1970 * 1000
        q.append(x); UserDefaults.standard.set(q, forKey: qKey)
        web?.evaluateJavaScript("window.vcIn&&vcIn()", completionHandler: nil)
    }
    func hear(seconds: Double, _ done: @escaping (String?) -> Void) {
        SFSpeechRecognizer.requestAuthorization { st in
            DispatchQueue.main.async {
                guard st == .authorized, let rec = self.rec, rec.isAvailable else { done(nil); return }
                AVAudioApplication.requestRecordPermission { ok in
                    DispatchQueue.main.async {
                        guard ok else { done(nil); return }
                        self.session(record: true)
                        let r = SFSpeechAudioBufferRecognitionRequest(); r.shouldReportPartialResults = true
                        if rec.supportsOnDeviceRecognition { r.requiresOnDeviceRecognition = true }
                        self.req = r
                        let inp = self.engine.inputNode, fmt = inp.outputFormat(forBus: 0)
                        inp.removeTap(onBus: 0)
                        inp.installTap(onBus: 0, bufferSize: 1024, format: fmt) { b, _ in r.append(b) }
                        self.engine.prepare(); try? self.engine.start()
                        var best = "", finished = false
                        let finish = {
                            guard !finished else { return }; finished = true
                            self.engine.stop(); inp.removeTap(onBus: 0); r.endAudio(); self.task?.cancel(); self.task = nil
                            done(best)
                        }
                        self.task = rec.recognitionTask(with: r) { res, err in
                            if let res { best = res.bestTranscription.formattedString; if res.isFinal { DispatchQueue.main.async { finish() } } }
                            if err != nil { DispatchQueue.main.async { finish() } }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish() }
                    }
                }
            }
        }
    }
}

enum LiveActHook { static func done() { Task { await LiveAct.apply("done") } } }

final class VoiceBridge: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        let vc = VoiceCoach.shared
        switch b["a"] as? String ?? "" {
        case "info": replyHandler(VoiceCoach.voiceInfo(), nil)
        case "say": vc.say(b["t"] as? String ?? ""); replyHandler(["ok": true], nil)
        case "start":
            vc.on = true; vc.listen = (b["listen"] as? Bool) ?? true
            vc.plan = (b["plan"] as? [[String: Any]]) ?? []; vc.idx = (b["i"] as? NSNumber)?.intValue ?? 0
            vc.keepAlive(true); vc.say(b["t"] as? String ?? "")
            replyHandler(["ok": true], nil)
        case "plan":
            vc.plan = (b["plan"] as? [[String: Any]]) ?? vc.plan; vc.idx = (b["i"] as? NSNumber)?.intValue ?? vc.idx
            replyHandler(["ok": true], nil)
        case "done": vc.setDone(fromLock: false); replyHandler(["ok": true], nil)
        case "mic": vc.command(); replyHandler(["ok": true], nil)
        case "stop":
            vc.clearTimers(); vc.say(b["t"] as? String ?? "") { vc.on = false; vc.keepAlive(false) }
            if (b["t"] as? String ?? "").isEmpty { vc.on = false; vc.keepAlive(false) }
            replyHandler(["ok": true], nil)
        case "drain":
            let q = UserDefaults.standard.array(forKey: vc.qKey) ?? []
            UserDefaults.standard.set([[String: Any]](), forKey: vc.qKey)
            replyHandler(["q": q], nil)
        default: replyHandler(["err": "azione sconosciuta"], nil)
        }
    }
}

// MARK: - Forma 2.0: widget, Siri, modalità Palestra
final class F2Hub {
    static let shared = F2Hub()
    weak var web: WKWebView?
    var lastReload = Date.distantPast
    func snap(_ data: Data) {
        FormaShared.defaults.set(data, forKey: "snap")
        UserDefaults.standard.set(data, forKey: "watchCtx")
        if Date().timeIntervalSince(lastReload) > 20 { lastReload = Date(); WidgetCenter.shared.reloadAllTimelines() }
    }
    func open(_ v: String) {
        UserDefaults.standard.set(v, forKey: "openV")
        web?.evaluateJavaScript("window.f2open&&f2open()", completionHandler: nil)
    }
}

final class F2Bridge: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let b = message.body as? [String: Any] ?? [:]
        let d = UserDefaults.standard
        switch b["a"] as? String ?? "" {
        case "snap":
            if let c = b["c"] as? [String: Any], JSONSerialization.isValidJSONObject(c), let data = try? JSONSerialization.data(withJSONObject: c) { F2Hub.shared.snap(data) }
            replyHandler(["ok": true], nil)
        case "siri":
            let q = d.array(forKey: "siriQueue") ?? []
            d.set([[String: Any]](), forKey: "siriQueue")
            replyHandler(["q": q], nil)
        case "open":
            let v = d.string(forKey: "openV"); d.removeObject(forKey: "openV")
            Task {
                var gym = false
                if let f = try? await GymFocusFilter.current { gym = f.openWorkout }
                await MainActor.run { replyHandler(["v": v ?? "", "gym": gym], nil) }
            }
        case "diet":
            guard #available(iOS 17.0, *) else { replyHandler(["ok": false], nil); return }
            Task { @MainActor in
                if (b["end"] as? Bool) == true { for a in Activity<FormaDietAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }; replyHandler(["ok": true], nil); return }
                let n: (String) -> Int = { (b[$0] as? NSNumber)?.intValue ?? 0 }
                let st = FormaDietAttributes.ContentState(k: n("k"), kt: max(1, n("kt")), p: n("p"), pt: max(1, n("pt")), line: b["line"] as? String ?? "")
                if let a = Activity<FormaDietAttributes>.activities.first { await a.update(ActivityContent(state: st, staleDate: nil)); replyHandler(["ok": true], nil); return }
                guard ActivityAuthorizationInfo().areActivitiesEnabled else { replyHandler(["ok": false, "err": "Attività in tempo reale disattivate"], nil); return }
                do { _ = try Activity.request(attributes: FormaDietAttributes(title: "Oggi"), content: ActivityContent(state: st, staleDate: Date().addingTimeInterval(8 * 3600))); replyHandler(["ok": true], nil) }
                catch { replyHandler(["ok": false, "err": error.localizedDescription], nil) }
            }
        default: replyHandler(["err": "azione sconosciuta"], nil)
        }
    }
}

// Siri: "Ehi Siri, segna su Forma che ho mangiato…"
enum SiriQ {
    static func add(_ m: [String: Any]) {
        let d = UserDefaults.standard
        var q = d.array(forKey: "siriQueue") as? [[String: Any]] ?? []
        var x = m; x["ts"] = Date().timeIntervalSince1970 * 1000; x["id"] = UUID().uuidString
        q.append(x); d.set(q, forKey: "siriQueue")
        DispatchQueue.main.async { F2Hub.shared.web?.evaluateJavaScript("window.siriIn&&siriIn()", completionHandler: nil) }
    }
    static func estimate(_ text: String) async -> [String: Int]? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let s = LanguageModelSession(instructions: "Sei un nutrizionista. Stima calorie e macronutrienti di porzioni italiane normali. Rispondi SOLO con JSON: {\"k\":kcal,\"p\":proteine_g,\"c\":carboidrati_g,\"f\":grassi_g}")
            if let r = try? await s.respond(to: text), let a = r.content.firstIndex(of: "{"), let z = r.content.lastIndex(of: "}"),
               let o = try? JSONSerialization.jsonObject(with: Data(r.content[a...z].utf8)) as? [String: Any] {
                var out: [String: Int] = [:]; for k in ["k", "p", "c", "f"] { out[k] = (o[k] as? NSNumber)?.intValue ?? 0 }
                return (out["k"] ?? 0) > 0 ? out : nil
            }
        }
        #endif
        return nil
    }
    static func mealOf(_ t: String) -> Int {
        let l = t.lowercased()
        if l.contains("colazione") { return 0 }; if l.contains("pranzo") { return 1 }; if l.contains("cena") { return 2 }; if l.contains("spuntino") || l.contains("merenda") { return 3 }
        let h = Calendar.current.component(.hour, from: Date())
        return h < 5 ? 2 : h < 10 ? 0 : h < 15 ? 1 : h < 18 ? 3 : 2
    }
}

struct LogMealIntent: AppIntent {
    static var title: LocalizedStringResource = "Segna un pasto"
    static var description: IntentDescription? = IntentDescription("Segna su Forma quello che hai mangiato.")
    @Parameter(title: "Cosa hai mangiato", requestValueDialog: "Cosa hai mangiato?") var food: String
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = SiriQ.mealOf(food)
        let est = await SiriQ.estimate(food)
        var item: [String: Any] = ["t": "meal", "n": food, "m": m]
        if let est { for (k, v) in est { item[k] = v } }
        SiriQ.add(item)
        let mn = ["colazione", "pranzo", "cena", "spuntino"][m]
        if let k = est?["k"] { return .result(dialog: "Segnato per \(mn): circa \(k) calorie.") }
        return .result(dialog: "Segnato per \(mn). Calcolo le calorie appena apri Forma.")
    }
}
struct WaterIntent: AppIntent {
    static var title: LocalizedStringResource = "Aggiungi acqua"
    @Parameter(title: "Millilitri", default: 250) var ml: Int
    func perform() async throws -> some IntentResult & ProvidesDialog {
        SiriQ.add(["t": "water", "ml": ml])
        return .result(dialog: "Aggiunti \(ml) millilitri d'acqua.")
    }
}
struct RemainingIntent: AppIntent {
    static var title: LocalizedStringResource = "Calorie rimaste"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let s = FormaShared.load()
        let left = s.kt - s.k, pl = max(0, s.pt - s.p)
        let msg = left >= 0 ? "Ti restano \(left) calorie e \(pl) grammi di proteine." : "Sei \(-left) calorie sopra l'obiettivo. Proteine mancanti: \(pl) grammi."
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}
struct TodayWorkoutIntent: AppIntent {
    static var title: LocalizedStringResource = "Allenamento di oggi"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let s = FormaShared.load()
        if s.tr.isEmpty { return .result(dialog: "Oggi è giorno di riposo.") }
        let msg = s.done ? "Oggi hai già fatto \(s.tr). Ottimo lavoro." : "Oggi ti tocca \(s.tr)."
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}
struct FormaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogMealIntent(), phrases: ["Segna su \(.applicationName)", "Segna un pasto su \(.applicationName)", "Segna su \(.applicationName) che ho mangiato", "Ho mangiato, segna su \(.applicationName)", "Aggiungi un pasto su \(.applicationName)"], shortTitle: "Segna un pasto", systemImageName: "fork.knife")
        AppShortcut(intent: WaterIntent(), phrases: ["Aggiungi acqua su \(.applicationName)", "Segna acqua su \(.applicationName)", "Ho bevuto, segna su \(.applicationName)"], shortTitle: "Aggiungi acqua", systemImageName: "drop.fill")
        AppShortcut(intent: RemainingIntent(), phrases: ["Quante calorie mi restano su \(.applicationName)", "Calorie rimaste su \(.applicationName)", "Come sto andando oggi su \(.applicationName)"], shortTitle: "Calorie rimaste", systemImageName: "flame")
        AppShortcut(intent: TodayWorkoutIntent(), phrases: ["Cosa mi tocca oggi su \(.applicationName)", "Allenamento di oggi su \(.applicationName)", "Che allenamento ho oggi su \(.applicationName)"], shortTitle: "Allenamento di oggi", systemImageName: "dumbbell.fill")
    }
}

// Concentrazione "Palestra": quando è attiva Forma apre la scheda del giorno
struct GymFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Modalità Palestra"
    static var description: IntentDescription? = IntentDescription("Quando questa Concentrazione è attiva, Forma apre direttamente l'allenamento di oggi.")
    @Parameter(title: "Apri l'allenamento", default: true) var openWorkout: Bool
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: openWorkout ? "Apre l'allenamento di oggi" : "Nessuna azione") }
    func perform() async throws -> some IntentResult {
        FormaShared.defaults.set(openWorkout, forKey: "focusGym")
        return .result()
    }
}
