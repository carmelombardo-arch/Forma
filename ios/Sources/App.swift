import UIKit
import WebKit
import HealthKit
import LocalAuthentication

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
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
}

// Serve i file dell'app da forma://app/ così localStorage ha un'origine stabile
final class SchemeHandler: NSObject, WKURLSchemeHandler {
    let base = Bundle.main.url(forResource: "www", withExtension: nil)!
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        var p = url.path
        if p.isEmpty || p == "/" { p = "/index.html" }
        let file = base.appendingPathComponent(String(p.dropFirst()))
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

final class WebVC: UIViewController, WKUIDelegate, WKNavigationDelegate, WKDownloadDelegate {
    var web: WKWebView!
    let handler = SchemeHandler()
    let health = HealthBridge()
    let bio = BioBridge()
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
        web.load(URLRequest(url: URL(string: "forma://app/index.html")!))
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
