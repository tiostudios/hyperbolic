import Foundation

@main struct Main {
    static func main() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(timeZone: cal.timeZone, year: 2026, month: 12, day: d, hour: h, minute: m))! }
        func block(_ s: Date, _ e: Date) -> DayBlock { DayBlock(id: "x", title: "x", start: s, end: e, kind: .done) }

        // Afternoon: 12:00 to midnight, no sleep, scale fits the height.
        let a = DayLayout.layout(now: at(13, 14, 20), blocks: [], availableHeight: 480, cal: cal)
        assert(a.windowStart == at(13, 12) && a.windowEnd == at(14, 0), "afternoon window")
        assert(a.segments.count == 1 && a.pointsPerHour == 40 && a.height == 480, "fits 480pt")
        assert(DayLayout.layout(now: at(13, 14, 20), blocks: [], availableHeight: 2000, cal: cal).pointsPerHour == 60, "capped at 60/h")
        assert(a.y(at(13, 18)) == 240 && a.y(at(14, 0)) == 480, "y maps linearly")
        assert(a.date(240) == at(13, 18) && a.date(0) == at(13, 12) && a.date(9999) == at(14, 0), "date inverts y")

        // Unpinned tasks stack back-to-back from the anchor, in queue order.
        let q = DayLayout.planned([("1", "a", 30, nil), ("2", "b", 90, nil), ("3", "c", 30, nil)], from: at(13, 14, 50))
        assert(q.map(\.start) == [at(13, 14, 50), at(13, 15, 20), at(13, 16, 50)] && q.last!.end == at(13, 17, 20), "stack")

        // A pin sits at its time; unpinned tasks fill the gap before it when they fit, else get pushed after it.
        let p = DayLayout.planned([("a", "a", 30, nil), ("b", "b", 60, nil), ("p", "p", 30, at(13, 15, 30)), ("c", "c", 30, nil)], from: at(13, 15))
        func s(_ id: String) -> Date { p.first { $0.id == id }!.start }
        assert(s("p") == at(13, 15, 30), "pin at its time")
        assert(s("a") == at(13, 15) && s("b") == at(13, 16) && s("c") == at(13, 17), "a fits the gap, b is pushed past the pin, c follows b")
        assert(p.map(\.id) == ["a", "p", "b", "c"], "sorted by start")

        // A pin in the past (or under the running task) starts at the anchor; two colliding pins go one after the other.
        let c = DayLayout.planned([("x", "x", 30, at(13, 10)), ("y", "y", 30, at(13, 15, 10)), ("z", "z", 15, nil)], from: at(13, 15))
        assert(c.map(\.start) == [at(13, 15), at(13, 15, 30), at(13, 16)], "\(c.map(\.start))")

        // Drop rules: snap to 5 min, never onto another pin.
        assert(DayLayout.snap(at(13, 15, 2)) == at(13, 15) && DayLayout.snap(at(13, 15, 3)) == at(13, 15, 5), "snap rounds")
        assert(DayLayout.snap(at(13, 15, 1), up: true) == at(13, 15, 5) && DayLayout.snap(at(13, 15), up: true) == at(13, 15), "snap up")
        // Resize: pixels to minutes (60pt/h = 1pt/min), 5 min steps, min 5 (or the caller's floor).
        assert(DayLayout.resizedMinutes(30, dy: 30, pointsPerHour: 60) == 60, "30pt at 60pt/h = 30 min")
        assert(DayLayout.resizedMinutes(30, dy: 1.4, pointsPerHour: 60) == 30 && DayLayout.resizedMinutes(30, dy: 3, pointsPerHour: 60) == 35, "snaps to 5")
        assert(DayLayout.resizedMinutes(30, dy: -500, pointsPerHour: 60) == 5, "min 5")
        assert(DayLayout.resizedMinutes(30, dy: -500, pointsPerHour: 60, min: 12) == 12, "running floor")
        assert(DayLayout.handleTop(blockTop: 100, bottom: 160) == 153 && DayLayout.handleTop(blockTop: 100, bottom: 120) == 120, "handle: centred on edge, below when short")
        assert(DayLayout.nearBottom(y: 168, bottoms: [160]) && DayLayout.nearBottom(y: 155, bottoms: [160]) && !DayLayout.nearBottom(y: 171, bottoms: [160]), "near-bottom reach")
        assert(DayLayout.resizedMinutes(60, dy: 20, pointsPerHour: 40) == 90, "scale: 20pt at 40pt/h = 30 min")
        let pins = p.filter { $0.id == "p" }
        assert(DayLayout.hitsPin(start: at(13, 15, 15), minutes: 30, except: "a", pins: pins), "overlaps the pin")
        assert(!DayLayout.hitsPin(start: at(13, 16), minutes: 30, except: "a", pins: pins), "right after the pin is free")
        assert(!DayLayout.hitsPin(start: at(13, 15, 30), minutes: 30, except: "p", pins: pins), "a pin never hits itself")

        // Extension cascade: only pins that now overlap move, to the previous end snapped up to 5 min; shrinking leaves pins.
        func pb(_ id: String, _ s: Date, _ m: Int, _ pin: Bool = true) -> (id: String, start: Date, minutes: Int, pinned: Bool) { (id, s, m, pin) }
        let run = pb("r", at(13, 14), 60, false)
        assert(DayLayout.pushedPins([run, pb("a", at(13, 15), 30)]).isEmpty, "room: no move")
        assert(DayLayout.pushedPins([pb("r", at(13, 14), 97, false), pb("a", at(13, 15), 30)]) == ["a": at(13, 15, 40)], "extend pushes one pin, snapped up")
        let two = DayLayout.pushedPins([pb("r", at(13, 14), 90, false), pb("a", at(13, 15), 60), pb("b", at(13, 16), 30), pb("c", at(13, 18), 30)])
        assert(two == ["a": at(13, 15, 30), "b": at(13, 16, 30)], "cascade through two pins, third has room: \(two)")
        assert(DayLayout.pushedPins([pb("r", at(13, 14), 30, false), pb("a", at(13, 15), 30)]).isEmpty, "shrink leaves pins")
        assert(DayLayout.pushedPins([pb("r", at(13, 14), 60, false), pb("u", at(13, 15), 60, false), pb("a", at(13, 15, 30), 30)]) == ["a": at(13, 16)], "unpinned flow pushes pin")

        // Placement resolution: the anchor is now (up to 5 min), the running end, and never before a finished block ends.
        assert(DayLayout.anchor(now: at(13, 14, 2), runEnd: nil, finishedEnds: [at(13, 13, 50)]) == at(13, 14, 5), "now, snapped up")
        assert(DayLayout.anchor(now: at(13, 14, 2), runEnd: at(13, 14, 40), finishedEnds: [at(13, 13, 50)]) == at(13, 14, 40), "after the running block")
        assert(DayLayout.anchor(now: at(13, 14, 5), runEnd: nil, finishedEnds: [at(13, 14, 12)]) == at(13, 14, 12), "after a finished block that ends later")
        let queue: [(id: String, title: String, minutes: Int, at: Date?)] =
            [("a", "a", 30, at(13, 14)), ("b", "b", 30, at(13, 14, 20)), ("c", "c", 30, at(13, 16)), ("u", "u", 15, nil)]
        let onDone = DayLayout.pushedQueue(queue, from: DayLayout.anchor(now: at(13, 14, 5), runEnd: nil, finishedEnds: [at(13, 14, 12)]))
        assert(onDone == ["a": at(13, 14, 15), "b": at(13, 14, 45)], "pins on a finished block move after it and cascade; c has room: \(onDone)")
        let onRun = DayLayout.pushedQueue(queue, from: DayLayout.anchor(now: at(13, 14, 5), runEnd: at(13, 15), finishedEnds: []))
        assert(onRun == ["a": at(13, 15), "b": at(13, 15, 30)], "pins under the running block move after it: \(onRun)")
        assert(DayLayout.pushedQueue([("p", "p", 30, at(13, 10))], from: at(13, 14, 2)) == ["p": at(13, 14, 5)], "a past pin floats to now")
        assert(DayLayout.pushedQueue([("p", "p", 30, at(13, 16))], from: at(13, 14, 2)).isEmpty, "a future pin stays")

        // Late night: sleep collapses around the task, like the design (23:00 to 08:00).
        let n = DayLayout.layout(now: at(14, 1, 10), blocks: [block(at(14, 0, 40), at(14, 1, 40)), block(at(14, 1, 40), at(14, 2, 10))], availableHeight: 400, cal: cal)
        assert(n.windowStart == at(13, 23) && n.windowEnd == at(14, 8), "night window")
        assert(n.segments.map(\.collapsed) == [false, true, false, true], "band, task, band")
        assert(n.segments[1].end == at(14, 0, 30) && n.segments[3].start == at(14, 2, 20), "task keeps a 10 min margin")
        assert(n.height <= 400 + 0.001, "fits")
        assert(abs(n.y(n.windowEnd) - n.height) < 1e-6, "y(end) is height")
        assert(abs(n.date(n.y(at(14, 1, 10))).timeIntervalSince(at(14, 1, 10))) < 1, "date inverts y across bands")

        // A plan crossing midnight in the evening reaches 08:00 and is flagged.
        let e = DayLayout.layout(now: at(13, 22), blocks: [block(at(13, 22), at(14, 0, 30))], availableHeight: 400, cal: cal)
        assert(e.windowEnd == at(14, 8), "window reaches morning")
        assert(DayLayout.endsPastMidnight(planEnd: at(14, 0, 30), now: at(13, 22), cal: cal), "past midnight")
        assert(!DayLayout.endsPastMidnight(planEnd: at(13, 17, 50), now: at(13, 14, 20), cal: cal), "evening plan is fine")
        assert(DayLayout.endsPastMidnight(planEnd: at(14, 2, 10), now: at(14, 1, 10), cal: cal), "after midnight, still flagged")
        print("daylayout ok")
    }
}
