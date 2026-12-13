import Foundation

enum ScreenChoice {
    static let follow = "follow", main = "main", builtin = "builtin"
    static let dwell = 0.7

    static func pick(pref: String, followID: UInt32?, ids: [UInt32], builtinID: UInt32? = nil) -> UInt32? {
        guard let main = ids.first else { return nil }
        let wanted = pref == follow ? followID : pref == builtin ? builtinID : UInt32(pref)
        return wanted.flatMap { ids.contains($0) ? $0 : nil } ?? main
    }
}

struct ScreenDwell {
    private var candidate: UInt32?
    private var since = 0.0

    mutating func update(_ id: UInt32?, now: Double) -> UInt32? {
        if id != candidate { candidate = id; since = now }
        return now - since >= ScreenChoice.dwell ? candidate : nil
    }
}
