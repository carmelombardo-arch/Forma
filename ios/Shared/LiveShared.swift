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
                if action == "add15" {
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
