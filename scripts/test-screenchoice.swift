import Foundation

@main struct Main {
    static func main() {
        let ids: [UInt32] = [1, 7, 9]
        assert(ScreenChoice.pick(pref: "main", followID: 7, ids: ids) == 1, "main")
        assert(ScreenChoice.pick(pref: "9", followID: nil, ids: ids) == 9, "fixed display")
        assert(ScreenChoice.pick(pref: "5", followID: nil, ids: ids) == 1, "disconnected falls back to main")
        assert(ScreenChoice.pick(pref: "follow", followID: nil, ids: ids) == 1, "follow starts on main")
        assert(ScreenChoice.pick(pref: "follow", followID: 7, ids: ids) == 7, "follow")
        assert(ScreenChoice.pick(pref: "follow", followID: 7, ids: [1, 9]) == 1, "followed display unplugged")
        assert(ScreenChoice.pick(pref: "follow", followID: 7, ids: []) == nil, "no screens")

        assert(ScreenChoice.pick(pref: "builtin", followID: 7, ids: [9, 1, 7], builtinID: 1) == 1, "built-in even when not main")
        assert(ScreenChoice.pick(pref: "builtin", followID: nil, ids: [9, 7], builtinID: nil) == 9, "lid closed falls back to main")

        var d = ScreenDwell()
        assert(d.update(1, now: 0) == nil && d.update(1, now: 0.5) == nil, "not yet")
        assert(d.update(1, now: 0.7) == 1, "dwelled")
        assert(d.update(7, now: 1.0) == nil && d.update(7, now: 1.6) == nil, "passing over resets")
        assert(d.update(1, now: 1.65) == nil && d.update(1, now: 2.0) == nil, "back and forth restarts")
        assert(d.update(1, now: 2.4) == 1, "settles")
        print("screenchoice ok")
    }
}
