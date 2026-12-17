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
        let days = max(1, min(365, (body["days"] as? NSNumber)?.intValue ?? 30))
        guard let steps = HKObjectType.quantityType(forIdentifier: .stepCount),
              let mass = HKObjectType.quantityType(forIdentifier: .bodyMass),
              let fat = HKObjectType.quantityType(forIdentifier: .bodyFatPercentage) else { reply(["err": "tipi di dati non disponibili"]); return }
        store.requestAuthorization(toShare: nil, read: [steps, mass, fat]) { ok, err in
            if !ok { reply(["err": err?.localizedDescription ?? "accesso negato"]); return }
            self.collect(days: days, steps: steps, mass: mass, fat: fat) { lines in reply(["txt": lines.joined(separator: "\n")]) }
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
