import Foundation

let formaGroup = "group.com.carmelombardo.forma.watch"

struct FCtx: Codable, Equatable {
    var d: String = ""
    var k: Int = 0
    var kt: Int = 2200
    var p: Int = 0
    var pt: Int = 120
    var c: Int = 0
    var ct: Int = 250
    var f: Int = 0
    var ft: Int = 70
    var w: Int = 0
    var wt: Int = 2000
    var tr: String = ""
    var done: Bool = false
    var u: Double = 0

    init() {}
    init(from dec: Decoder) throws {
        let x = try dec.container(keyedBy: CodingKeys.self)
        func i(_ k: CodingKeys, _ def: Int) -> Int {
            if let v = try? x.decode(Int.self, forKey: k) { return v }
            if let v = try? x.decode(Double.self, forKey: k) { return Int(v.rounded()) }
            return def
        }
        d = (try? x.decode(String.self, forKey: .d)) ?? ""
        k = i(.k, 0); kt = i(.kt, 2200); p = i(.p, 0); pt = i(.pt, 120)
        c = i(.c, 0); ct = i(.ct, 250); f = i(.f, 0); ft = i(.ft, 70)
        w = i(.w, 0); wt = i(.wt, 2000)
        tr = (try? x.decode(String.self, forKey: .tr)) ?? ""
        done = (try? x.decode(Bool.self, forKey: .done)) ?? false
        u = (try? x.decode(Double.self, forKey: .u)) ?? 0
    }

    static func today() -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
    /// Stesso obiettivo, ma i totali ripartono da zero se il giorno è cambiato.
    var forToday: FCtx {
        var c = self
        if c.d != FCtx.today() { c.d = FCtx.today(); c.k = 0; c.p = 0; c.c = 0; c.f = 0; c.w = 0; c.done = false; c.tr = "" }
        return c
    }
    var left: Int { kt - k }

    static func load() -> FCtx {
        guard let data = UserDefaults(suiteName: formaGroup)?.data(forKey: "ctx"),
              let c = try? JSONDecoder().decode(FCtx.self, from: data) else { return FCtx() }
        return c
    }
    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults(suiteName: formaGroup)?.set(data, forKey: "ctx") }
    }
}
