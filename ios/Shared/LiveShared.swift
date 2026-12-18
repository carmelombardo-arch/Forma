import Foundation
import ActivityKit
import AppIntents

// Dati della Live Activity dell'allenamento, condivisi tra app e widget
struct FormaWorkoutAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var exercise: String
        var setInfo: String
        var next: String
        var restEnd: Date?
        var restSecs: Int
        var done: Int
        var total: Int
    }
    var title: String
}

extension Notification.Name {
    static let formaLive = Notification.Name("formaLive")
}

enum LiveAct {
    static let pendingKey = "formaPending"

    // Aggiorna subito la Live Activity e lascia l'azione in coda per la pagina
    @MainActor static func apply(_ action: String) async {
        if #available(iOS 16.2, *) {
            for act in Activity<FormaWorkoutAttributes>.activities {
                var st = act.content.state
                let now = Date()
                if action == "mic" {
                    continue
                } else if action == "add15" {
                    let base = max(st.restEnd ?? now, now)
                    st.restEnd = base.addingTimeInterval(15)
                } else {
                    st.done = min(st.total, st.done + 1)
                    st.restEnd = now.addingTimeInterval(TimeInterval(st.restSecs))
                }
                await act.update(ActivityContent(state: st, staleDate: nil))
            }
        }
        var p = UserDefaults.standard.stringArray(forKey: pendingKey) ?? []
        p.append(action + "@" + String(Int(Date().timeIntervalSince1970 * 1000)))
        UserDefaults.standard.set(p, forKey: pendingKey)
        NotificationCenter.default.post(name: .formaLive, object: action)
    }
}

@available(iOS 17.0, *)
struct SetDoneIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Serie fatta"
    init() {}
    func perform() async throws -> some IntentResult {
        await LiveAct.apply("done")
        return .result()
    }
}

@available(iOS 17.0, *)
struct AddRestIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Più 15 secondi"
    init() {}
    func perform() async throws -> some IntentResult {
        await LiveAct.apply("add15")
        return .result()
    }
}

@available(iOS 17.0, *)
struct MicIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Parla con Tereo"
    init() {}
    func perform() async throws -> some IntentResult {
        await LiveAct.apply("mic")
        return .result()
    }
}

// Barra della dieta sulla schermata di blocco
struct FormaDietAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var k: Int
        var kt: Int
        var p: Int
        var pt: Int
        var line: String
    }
    var title: String
}

// Dati condivisi con i widget (App Group)
enum FormaShared {
    static let group = "group.com.carmelombardo.forma"
    static var defaults: UserDefaults { UserDefaults(suiteName: group) ?? .standard }
    struct Snap: Codable {
        var d: String = ""
        var k: Int = 0, kt: Int = 2200, p: Int = 0, pt: Int = 120, c: Int = 0, ct: Int = 250, f: Int = 0, ft: Int = 70
        var w: Int = 0, wt: Int = 2000
        var tr: String = "", done: Bool = false
        var rdy: Int? = nil
        var tip: String? = nil
        var wgt: Double? = nil
        var trend: String? = nil
        var u: Double = 0
        init() {}
        init(from dec: Decoder) throws {
            let c = try dec.container(keyedBy: CodingKeys.self)
            func i(_ k: CodingKeys, _ v: Int) -> Int {
                if let x = try? c.decodeIfPresent(Int.self, forKey: k) { return x }
                if let x = try? c.decodeIfPresent(Double.self, forKey: k) { return Int(x.rounded()) }
                return v
            }
            d = (try? c.decodeIfPresent(String.self, forKey: .d)) ?? ""
            k = i(.k, 0); kt = i(.kt, 2200); p = i(.p, 0); pt = i(.pt, 120); self.c = i(.c, 0); ct = i(.ct, 250); f = i(.f, 0); ft = i(.ft, 70)
            w = i(.w, 0); wt = i(.wt, 2000)
            tr = (try? c.decodeIfPresent(String.self, forKey: .tr)) ?? ""
            done = (try? c.decodeIfPresent(Bool.self, forKey: .done)) ?? false
            rdy = try? c.decodeIfPresent(Int.self, forKey: .rdy)
            tip = try? c.decodeIfPresent(String.self, forKey: .tip)
            wgt = try? c.decodeIfPresent(Double.self, forKey: .wgt)
            trend = try? c.decodeIfPresent(String.self, forKey: .trend)
            u = (try? c.decodeIfPresent(Double.self, forKey: .u)) ?? 0
        }
    }
    static func load() -> Snap {
        guard let d = defaults.data(forKey: "snap"), let s = try? JSONDecoder().decode(Snap.self, from: d) else { return Snap() }
        return s
    }
}
