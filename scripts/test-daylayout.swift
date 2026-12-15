import Foundation

@main struct Main {
    static func main() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(timeZone: cal.timeZone, year: 2026, month: 12, day: d, hour: h, minute: m))! }
        func block(_ s: Date, _ e: Date) -> DayBlock { DayBlock(id: "x", title: "x", start: s, end: e, kind: .done) }

        let a = DayLayout.layout(now: at(13, 14, 20), blocks: [], cal: cal)
        assert(a.windowStart == at(13, 12) && a.windowEnd == at(14, 8), "afternoon window runs to tomorrow 08:00")
        assert(a.segments.map(\.collapsed) == [false, true] && a.segments[1].start == at(14, 0), "tomorrow's sleep is one collapsed band")
        assert(DayLayout.pointsPerHour == 240, "a 30 min block is 120pt")
        assert(abs(a.y(at(13, 14, 30)) - a.y(at(13, 14)) - 120) < 1e-9, "30 min == 120pt")
        assert(abs(a.y(at(13, 14, 5)) - a.y(at(13, 14)) - 20) < 1e-9 && abs(a.y(at(13, 14, 10)) - a.y(at(13, 14)) - 40) < 1e-9, "5 min == 20pt, 10 min == 40pt")
        assert(abs(a.height - (12 * 240 + 16)) < 1e-9, "height grows with the range: 12 open hours plus one band")
        assert(abs(a.y(at(13, 18)) - 1440) < 1e-9 && abs(a.y(at(14, 0)) - 2880) < 1e-9 && abs(a.y(at(14, 8)) - 2896) < 1e-9, "y maps linearly")
        assert(abs(a.date(1440).timeIntervalSince(at(13, 18))) < 1e-3 && a.date(0) == at(13, 12) && a.date(99999) == at(14, 8), "date inverts y")
        assert(abs(a.date(a.y(at(13, 15)) + 20).timeIntervalSince(at(13, 15, 5))) < 1e-3, "a 5 min step is 20pt")

        let parts = a.parts(cal: cal)
        assert(parts.map(\.part.name) == ["Lunch", "Afternoon", "Dinner", "Evening"], "parts before the window are dropped: \(parts.map(\.part.name))")
        assert(parts[0].top == 0 && abs(parts[0].bottom - a.y(at(13, 14))) < 1e-9, "lunch is clipped to the window start")
        assert(abs(parts[3].top - a.y(at(13, 20))) < 1e-9 && abs(parts[3].bottom - a.y(at(14, 0))) < 1e-9, "evening ends at midnight")
        assert(parts.allSatisfy { $0.bottom <= a.y(at(14, 0)) }, "nothing inside tomorrow's sleep band")
        let night = DayLayout.layout(now: at(13, 0, 30), blocks: [], cal: cal)
        assert(night.parts(cal: cal).map(\.part.name) == ["Evening"] && night.parts(cal: cal)[0].top == 0, "after midnight only yesterday's evening shows: \(night.parts(cal: cal))")
        assert(DayLayout.layout(now: at(13, 5), blocks: [], cal: cal).parts(cal: cal).isEmpty, "a window that is all sleep has no parts")

        assert(DayLayout.dayParts.allSatisfy { $0.name.unicodeScalars.allSatisfy(\.isASCII) }, "no emoji in part names")
        assert(DayLayout.status(now: at(13, 15, 2), cal: cal) == "Afternoon block · 178m left · next: Dinner 18:00", DayLayout.status(now: at(13, 15, 2), cal: cal))
        assert(DayLayout.status(now: at(13, 12), cal: cal) == "Lunch · 120m left · next: Afternoon block 14:00", "a part starts at its hour")
        assert(DayLayout.status(now: at(13, 8, 30), cal: cal) == "Breakfast · 30m left · next: Morning block 09:00", "breakfast")
        assert(DayLayout.status(now: at(13, 23, 59), cal: cal) == "Evening · 1m left · next: Breakfast 08:00", "evening points at tomorrow's breakfast")
        assert(DayLayout.status(now: at(13, 3), cal: cal) == "Night · next: Breakfast 08:00", "before 08:00 is night")

        let late = DayLayout.layout(now: at(13, 22), blocks: [DayBlock(id: "q", title: "q", start: at(14, 0, 15), end: at(14, 0, 45), kind: .queued)], cal: cal)
        assert(late.windowEnd == at(14, 8), "evening window ends tomorrow 08:00")
        let lateSpan = late.span(DayBlock(id: "q", title: "q", start: at(14, 0, 15), end: at(14, 0, 45), kind: .queued))
        assert(lateSpan != nil && lateSpan!.bottom - lateSpan!.top > 10 && lateSpan!.bottom <= late.height, "00:15 tomorrow is drawn inside the layout")
        assert(!late.segments.contains { $0.collapsed && $0.start < at(14, 0, 45) && $0.end > at(14, 0, 15) }, "the band opens around it")
        assert(DayLayout.dropStart(late.date(late.height + 500), minutes: 30, earliest: at(13, 22, 5), windowEnd: late.windowEnd) == at(14, 7, 30), "a drop below the end is clamped to end minus length")
        assert(DayLayout.dropStart(at(13, 21), minutes: 30, earliest: at(13, 22, 5), windowEnd: late.windowEnd) == at(13, 22, 5), "never in the past")
        assert(DayLayout.dropStart(at(13, 23, 2), minutes: 30, earliest: at(13, 22, 5), windowEnd: late.windowEnd) == at(13, 23), "inside the window it snaps")

        let done = DayBlock(id: "d", title: "d", start: at(13, 19, 20), end: at(13, 21, 21), kind: .done)
        let clip = DayLayout.layout(now: at(13, 22, 24), blocks: [done], cal: cal)
        assert(clip.windowStart == at(13, 20), "window start stays now-2h")
        assert(clip.span(DayBlock(id: "e", title: "e", start: at(13, 18), end: at(13, 19, 59), kind: .done)) == nil, "fully before the window is not drawn")
        let clipped = clip.span(done)
        assert(clipped != nil && clipped!.top == 0 && abs(clipped!.bottom - clip.y(at(13, 21, 21))) < 1e-9, "a done block that started before the window is clipped at the top")

        let q = DayLayout.planned([("1", "a", 30, nil), ("2", "b", 90, nil), ("3", "c", 30, nil)], from: at(13, 14, 50))
        assert(q.map(\.start) == [at(13, 14, 50), at(13, 15, 20), at(13, 16, 50)] && q.last!.end == at(13, 17, 20), "stack")

        let p = DayLayout.planned([("a", "a", 30, nil), ("b", "b", 60, nil), ("p", "p", 30, at(13, 15, 30)), ("c", "c", 30, nil)], from: at(13, 15))
        func s(_ id: String) -> Date { p.first { $0.id == id }!.start }
        assert(s("p") == at(13, 15, 30), "pin at its time")
        assert(s("a") == at(13, 15) && s("b") == at(13, 16) && s("c") == at(13, 17), "a fits the gap, b is pushed past the pin, c follows b")
        assert(p.map(\.id) == ["a", "p", "b", "c"], "sorted by start")

        let c = DayLayout.planned([("x", "x", 30, at(13, 10)), ("y", "y", 30, at(13, 15, 10)), ("z", "z", 15, nil)], from: at(13, 15))
        assert(c.map(\.start) == [at(13, 15), at(13, 15, 30), at(13, 16)], "\(c.map(\.start))")

        func nid(_ qs: [(id: String, title: String, minutes: Int, at: Date?)]) -> String? { DayLayout.nextId(qs, from: at(13, 15)) }
        assert(nid([("old", "o", 30, at(13, 17)), ("new", "n", 30, at(13, 16))]) == "new", "later-created task dragged before the earlier one is next")
        assert(nid([("old", "o", 30, at(13, 17)), ("new", "n", 30, at(13, 16))]) != "old", "creation order no longer decides")
        assert(nid([("pin", "p", 30, at(13, 15)), ("u", "u", 30, nil)]) == "pin" && nid([("pin", "p", 30, at(13, 16)), ("u", "u", 30, nil)]) == "u", "unpinned task flowing into an earlier gap becomes next")
        assert(nid([]) == nil, "empty queue has no next")

        assert(DayLayout.snap(at(13, 15, 2)) == at(13, 15) && DayLayout.snap(at(13, 15, 3)) == at(13, 15, 5), "snap rounds")
        assert(DayLayout.snap(at(13, 15, 1), up: true) == at(13, 15, 5) && DayLayout.snap(at(13, 15), up: true) == at(13, 15), "snap up")
        assert(DayLayout.resizedMinutes(30, dy: 30, pointsPerHour: 60) == 60, "30pt at 60pt/h = 30 min")
        assert(DayLayout.resizedMinutes(30, dy: 1.4, pointsPerHour: 60) == 30 && DayLayout.resizedMinutes(30, dy: 3, pointsPerHour: 60) == 35, "snaps to 5")
        assert(DayLayout.resizedMinutes(30, dy: -500, pointsPerHour: 60) == 5, "min 5")
        assert(DayLayout.resizedMinutes(30, dy: -500, pointsPerHour: 60, min: 12) == 12, "running floor")
        assert(DayLayout.handleTop(bottom: 160) == 155 && DayLayout.handleTop(bottom: 120) == 115, "handle: centred on the bottom edge")
        assert(DayLayout.nearBottom(y: 168, bottoms: [160]) && DayLayout.nearBottom(y: 155, bottoms: [160]) && !DayLayout.nearBottom(y: 154, bottoms: [160]) && !DayLayout.nearBottom(y: 171, bottoms: [160]), "near-bottom reach")
        assert(DayLayout.resizedMinutes(60, dy: 20, pointsPerHour: 40) == 90, "scale: 20pt at 40pt/h = 30 min")
        assert(DayLayout.resizedMinutes(30, dy: 20, pointsPerHour: DayLayout.pointsPerHour) == 35, "20pt at the fixed scale = 5 min")
        let day: [(id: String, title: String, minutes: Int, at: Date?)] =
            [("a", "a", 30, at(13, 15)), ("b", "b", 30, at(13, 15, 30)), ("x", "x", 30, at(13, 17)), ("c", "c", 30, at(13, 18)), ("u", "u", 15, nil)]
        let onTop = DayLayout.dropped(day, moving: "x", to: at(13, 15), from: at(13, 14, 5))
        assert(onTop == ["x": at(13, 15), "a": at(13, 15, 30), "b": at(13, 16)], "drop on a queued block takes its slot and pushes it and the next one; c has room: \(onTop)")
        let midway = DayLayout.dropped(day, moving: "x", to: at(13, 15, 15), from: at(13, 14, 5))
        assert(midway == ["x": at(13, 15, 15), "a": at(13, 15, 45), "b": at(13, 16, 15)], "a block the drop overlaps from above is pushed after it: \(midway)")
        assert(DayLayout.dropped(day, moving: "a", to: at(13, 16), from: at(13, 14, 5)) == ["a": at(13, 16)], "moving later leaves the old place empty and pulls nothing")
        assert(DayLayout.dropped(day, moving: "b", to: at(13, 14, 30), from: at(13, 14, 5)) == ["b": at(13, 14, 30)], "moving up into a gap pulls nothing")
        assert(DayLayout.dropped(day, moving: "a", to: at(13, 15), from: at(13, 14, 5)).isEmpty, "dropping in place writes nothing")
        assert(DayLayout.dropped(day, moving: "u", to: at(13, 16), from: at(13, 14, 5)) == ["u": at(13, 16)], "an unpinned block gets pinned where it lands")
        let afterRun = DayLayout.anchor(now: at(13, 14, 5), runEnd: at(13, 15), finishedEnds: [])
        let ontoRun = DayLayout.dropStart(at(13, 14, 30), minutes: 30, earliest: DayLayout.snap(afterRun, up: true), windowEnd: at(14, 8))
        assert(ontoRun == at(13, 15), "a drop onto the running block lands right after it")
        assert(DayLayout.dropped(day, moving: "x", to: ontoRun, from: afterRun) == ["x": at(13, 15), "a": at(13, 15, 30), "b": at(13, 16)], "and still pushes the queue")
        let nowOnly = DayLayout.anchor(now: at(13, 14, 2), runEnd: nil, finishedEnds: [at(13, 13, 50)])
        assert(DayLayout.dropStart(at(13, 12), minutes: 30, earliest: DayLayout.snap(nowOnly, up: true), windowEnd: at(14, 8)) == at(13, 14, 5), "a drop into the past lands at the earliest slot")

        func pb(_ id: String, _ s: Date, _ m: Int, _ pin: Bool = true) -> (id: String, start: Date, minutes: Int, pinned: Bool) { (id, s, m, pin) }
        let run = pb("r", at(13, 14), 60, false)
        assert(DayLayout.pushedPins([run, pb("a", at(13, 15), 30)]).isEmpty, "room: no move")
        assert(DayLayout.pushedPins([pb("r", at(13, 14), 97, false), pb("a", at(13, 15), 30)]) == ["a": at(13, 15, 40)], "extend pushes one pin, snapped up")
        let two = DayLayout.pushedPins([pb("r", at(13, 14), 90, false), pb("a", at(13, 15), 60), pb("b", at(13, 16), 30), pb("c", at(13, 18), 30)])
        assert(two == ["a": at(13, 15, 30), "b": at(13, 16, 30)], "cascade through two pins, third has room: \(two)")
        assert(DayLayout.pushedPins([pb("r", at(13, 14), 30, false), pb("a", at(13, 15), 30)]).isEmpty, "shrink leaves pins")
        assert(DayLayout.pushedPins([pb("r", at(13, 14), 60, false), pb("u", at(13, 15), 60, false), pb("a", at(13, 15, 30), 30)]) == ["a": at(13, 16)], "unpinned flow pushes pin")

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

        let n = DayLayout.layout(now: at(14, 1, 10), blocks: [block(at(14, 0, 40), at(14, 1, 40)), block(at(14, 1, 40), at(14, 2, 10))], cal: cal)
        assert(n.windowStart == at(13, 23) && n.windowEnd == at(14, 8), "night window")
        assert(n.segments.map(\.collapsed) == [false, true, false, true], "band, task, band")
        assert(n.segments[1].end == at(14, 0, 30) && n.segments[3].start == at(14, 2, 20), "task keeps a 10 min margin")
        assert(abs(n.height - (2 * 16 + 170.0 / 60 * 240)) < 1e-6, "two bands plus 23:00-00:00 and 00:30-02:20 at the fixed scale")
        assert(abs(n.y(n.windowEnd) - n.height) < 1e-6, "y(end) is height")
        assert(abs(n.date(n.y(at(14, 1, 10))).timeIntervalSince(at(14, 1, 10))) < 1, "date inverts y across bands")

        assert(DayLayout.minBlockHeight == 20 && DayLayout.minBlockSeconds == 300, "min block is 5 min == 20pt")
        let short = DayBlock(id: "s", title: "s", start: at(13, 13, 25), end: at(13, 13, 26), kind: .done)
        let sl = DayLayout.layout(now: at(13, 14), blocks: [short], cal: cal)
        let ss = sl.span(short)!
        assert(abs(ss.top - sl.y(at(13, 13, 25))) < 1e-9 && abs(ss.bottom - ss.top - 20) < 1e-9, "a 1 min done block starts at its start and is drawn 20pt")
        let eight = DayBlock(id: "8", title: "8", start: at(13, 13, 25), end: at(13, 13, 33), kind: .done)
        assert(abs(sl.span(eight)!.bottom - sl.span(eight)!.top - 32) < 1e-9, "an 8 min block keeps its real 32pt")
        assert(abs(clipped!.bottom - clipped!.top - (clip.y(at(13, 21, 21)))) < 1e-9, "a long block keeps its real height")
        let next = DayBlock(id: "n", title: "n", start: at(13, 13, 28), end: at(13, 14), kind: .running)
        assert(DayLayout.lanes([short, next]).mapValues(\.count) == ["s": 2, "n": 2], "a block starting under a short block's drawn end gets its own lane")
        let later = DayBlock(id: "l", title: "l", start: at(13, 13, 30), end: at(13, 14), kind: .running)
        assert(DayLayout.lanes([short, later]).mapValues(\.count) == ["s": 1, "l": 1], "past the drawn end there is no overlap")

        var t = at(13, 12), mixed: [DayBlock] = []
        for (i, m) in [5, 5, 5, 5, 10, 10, 10, 10].enumerated() {
            mixed.append(DayBlock(id: "\(i)", title: "\(i)", start: t, end: t.addingTimeInterval(TimeInterval(m * 60)), kind: .done))
            t = t.addingTimeInterval(TimeInterval(m * 60))
        }
        assert(t == at(13, 13), "the mixed stack fills one hour")
        assert(DayLayout.lanes(mixed).values.allSatisfy { $0 == (0, 1) }, "8 back-to-back 5 and 10 min blocks get no lanes")
        let ml = DayLayout.layout(now: at(13, 14), blocks: mixed, cal: cal)
        let spans = mixed.map { ml.span($0)! }
        assert(zip(spans, spans.dropFirst()).allSatisfy { abs($0.bottom - $1.top) < 1e-9 }, "the mixed stack draws edge to edge without overlap")
        assert(spans.map { $0.bottom - $0.top }.map { Int($0.rounded()) } == [20, 20, 20, 20, 40, 40, 40, 40], "5 min == 20pt, 10 min == 40pt")

        let e = DayLayout.layout(now: at(13, 22), blocks: [block(at(13, 22), at(14, 0, 30))], cal: cal)
        assert(e.windowEnd == at(14, 8), "window reaches morning")
        print("daylayout ok")
    }
}
