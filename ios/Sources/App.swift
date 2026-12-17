import UIKit
import WebKit
import HealthKit
import LocalAuthentication
import UserNotifications
import ActivityKit
import VisionKit
import BackgroundTasks
#if canImport(FoundationModels)
import FoundationModels
#endif

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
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
        let days = max(1, min(365, (body["days"] as? NSNumber)?.intValue ?? 30))
        guard let steps = HKObjectType.quantityType(forIdentifier: .stepCount),
              let mass = HKObjectType.quantityType(forIdentifier: .bodyMass),
              let fat = HKObjectType.quantityType(forIdentifier: .bodyFatPercentage) else { reply(["err": "tipi di dati non disponibili"]); return }
        store.requestAuthorization(toShare: nil, read: [steps, mass, fat]) { ok, err in
            if !ok { reply(["err": err?.localizedDescription ?? "accesso negato"]); return }
            self.collect(days: days, steps: steps, mass: mass, fat: fat) { lines in reply(["txt": lines.joined(separator: "\n")]) }
        }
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
        if let g = response.notification.request.content.userInfo["group"] as? String, !g.isEmpty {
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
