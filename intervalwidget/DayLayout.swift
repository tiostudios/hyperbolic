import Foundation

struct DayBlock: Identifiable, Equatable {
    enum Kind { case done, notDone, running, queued }
    let id: String
    let title: String
    let start: Date
    let end: Date
    let kind: Kind
}

/// Pure math for the Queue tab's day timeline: window, sleep bands, hour scale, queue stacking.
enum DayLayout {
    static let bandHeight = 16.0
    static let maxPointsPerHour = 60.0
    static let sleepHours = 8
    /// Sleep around a task stays open this long on each side.
    static let margin: TimeInterval = 600
    /// A sleep leftover shorter than this is not worth a band.
    static let minBand: TimeInterval = 900

    struct Segment: Equatable { let start: Date; let end: Date; let collapsed: Bool }
    struct Label: Equatable { let time: Date; let y: Double }

    struct Result {
        let windowStart: Date
        let windowEnd: Date
        let segments: [Segment]
        let pointsPerHour: Double
        let height: Double
        let labels: [Label]

        func y(_ d: Date) -> Double {
            var top = 0.0
            for s in segments {
                let h = s.collapsed ? bandHeight : s.end.timeIntervalSince(s.start) / 3600 * pointsPerHour
                if d < s.end { return top + h * min(max(d.timeIntervalSince(s.start) / s.end.timeIntervalSince(s.start), 0), 1) }
                top += h
            }
            return top
        }

        /// Inverse of `y`: the time at a point on the timeline (inside a sleep band, proportional).
        func date(_ y: Double) -> Date {
            var top = 0.0
            for s in segments {
                let h = s.collapsed ? bandHeight : s.end.timeIntervalSince(s.start) / 3600 * pointsPerHour
                if y < top + h { return s.start.addingTimeInterval(s.end.timeIntervalSince(s.start) * max(y - top, 0) / h) }
                top += h
            }
            return windowEnd
        }
    }

    /// Queued tasks laid out from `from` (now, or the running task's end). Pinned ones sit at their time, never before
    /// `from` and pushed past an earlier pin if two collide; unpinned ones go back-to-back in queue order, each in the
    /// first gap after the previous one that fits, so a pin pushes the following unpinned tasks later.
    static func planned(_ queue: [(id: String, title: String, minutes: Int, at: Date?)], from: Date) -> [DayBlock] {
        func block(_ q: (id: String, title: String, minutes: Int, at: Date?), _ s: Date) -> DayBlock {
            DayBlock(id: q.id, title: q.title, start: s, end: s.addingTimeInterval(TimeInterval(q.minutes * 60)), kind: .queued)
        }
        var pins: [DayBlock] = []
        for q in queue.filter({ $0.at != nil }).sorted(by: { $0.at! < $1.at! }) {
            pins.append(block(q, max(q.at!, pins.last?.end ?? from, from)))
        }
        var t = from, flow: [DayBlock] = []
        for q in queue where q.at == nil {
            let d = TimeInterval(q.minutes * 60)
            while let p = pins.first(where: { $0.start < t.addingTimeInterval(d) && $0.end > t }) { t = p.end }
            flow.append(block(q, t))
            t = t.addingTimeInterval(d)
        }
        return (pins + flow).sorted { $0.start < $1.start }
    }

    /// Extension cascade: walk `blocks` in time order (running block first, unpinned ones at their flowed start); a pinned
    /// block that starts before the previous block ends moves to that end (snapped up to 5 min), and so on down the day.
    /// Returns only the pins that moved. Pins never move earlier, so shrinking leaves them where they are.
    static func pushedPins(_ blocks: [(id: String, start: Date, minutes: Int, pinned: Bool)]) -> [String: Date] {
        var moved: [String: Date] = [:], prevEnd = Date.distantPast
        for b in blocks {
            var s = b.start
            if b.pinned { if s < prevEnd { s = snap(prevEnd, up: true); moved[b.id] = s } } else { s = max(s, prevEnd) }
            prevEnd = s.addingTimeInterval(TimeInterval(b.minutes * 60))
        }
        return moved
    }

    /// Side-by-side lanes for blocks that overlap in time (past and running ones; queued blocks never overlap): each
    /// cluster of transitively overlapping blocks splits its width evenly. Returns lane index and lane count per id.
    static func lanes(_ blocks: [DayBlock]) -> [String: (lane: Int, count: Int)] {
        var out: [String: (lane: Int, count: Int)] = [:]
        var cluster: [(id: String, lane: Int)] = [], laneEnds: [Date] = [], clusterEnd = Date.distantPast
        func flush() { for c in cluster { out[c.id] = (c.lane, laneEnds.count) }; cluster = []; laneEnds = [] }
        for b in blocks.sorted(by: { $0.start < $1.start }) {
            if b.start >= clusterEnd { flush() }
            let lane = laneEnds.firstIndex { $0 <= b.start } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(b.end) } else { laneEnds[lane] = b.end }
            cluster.append((b.id, lane)); clusterEnd = max(clusterEnd, b.end)
        }
        flush()
        return out
    }

    /// Earliest a queued task may start: now (rounded up to 5 min) or the running block's end, and never before a finished
    /// block ends. Finished and running blocks never move; queued ones are planned after them.
    static func anchor(now: Date, runEnd: Date?, finishedEnds: [Date]) -> Date {
        ([runEnd ?? snap(now, up: true), now] + finishedEnds).max()!
    }

    /// Pins to move for the whole queue: a pin before `from` (the anchor) slides to it, rounded up to 5 min, and the pins
    /// after it cascade in order. Only queued ids come back, so finished and running rows are never written.
    static func pushedQueue(_ queue: [(id: String, title: String, minutes: Int, at: Date?)], from: Date) -> [String: Date] {
        let pins = Dictionary(queue.map { ($0.id, $0.at) }, uniquingKeysWith: { a, _ in a })
        let mins = Dictionary(queue.map { ($0.id, $0.minutes) }, uniquingKeysWith: { a, _ in a })
        // A zero-minute block ending at `from` stands in for everything already started.
        var blocks: [(id: String, start: Date, minutes: Int, pinned: Bool)] = [("", from, 0, false)]
        for b in planned(queue, from: from) {
            let at = pins[b.id] ?? nil
            blocks.append((b.id, at ?? b.start, mins[b.id] ?? 0, at != nil))
        }
        return pushedPins(blocks)
    }

    /// Five-minute grid (local time zones are whole multiples of 5 min, so this matches the wall clock).
    static func snap(_ d: Date, up: Bool = false) -> Date {
        let n = d.timeIntervalSinceReferenceDate / 300
        return Date(timeIntervalSinceReferenceDate: (up ? n.rounded(.up) : n.rounded()) * 300)
    }

    /// Bottom-border drag: a block of `minutes` dragged `dy` points (at `pointsPerHour`) snaps to 5 min, never below `min`.
    static func resizedMinutes(_ minutes: Int, dy: Double, pointsPerHour: Double, min floor: Int = 5) -> Int {
        max(Int(((Double(minutes) + dy / pointsPerHour * 60) / 5).rounded()) * 5, floor)
    }

    /// Resize handle for a block spanning `top...bottom`: 14pt centred on the bottom edge (7 in, 7 out); a block under 24pt
    /// keeps its bottom 8pt for moving, so the handle sits fully below it.
    static let handleHeight = 14.0, handleReach = 10.0
    static func handleTop(blockTop: Double, bottom: Double) -> Double {
        bottom - blockTop < 24 ? bottom : bottom - handleHeight / 2
    }
    /// A click this close under a block's bottom edge belongs to its resize zone, not to "add a task".
    static func nearBottom(y: Double, bottoms: [Double]) -> Bool { bottoms.contains { y >= $0 - handleHeight / 2 && y <= $0 + handleReach } }

    /// A drop may not land on another pinned task (unpinned ones just move out of the way).
    static func hitsPin(start: Date, minutes: Int, except id: String, pins: [DayBlock]) -> Bool {
        let end = start.addingTimeInterval(TimeInterval(minutes * 60))
        return pins.contains { $0.id != id && $0.start < end && $0.end > start }
    }

    /// Orange rule: the plan runs past the midnight that closes the current waking day (waking day starts at 08:00).
    static func endsPastMidnight(planEnd: Date, now: Date, cal: Calendar = .current) -> Bool {
        let wake = now.addingTimeInterval(-TimeInterval(sleepHours * 3600))
        return planEnd >= cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: wake)!)
    }

    /// Two hours before now (floored to the hour) to midnight; before 08:00, to 08:00; a plan past midnight reaches 08:00 next day.
    static func window(now: Date, planEnd: Date, cal: Calendar = .current) -> (Date, Date) {
        let hourStart = cal.dateInterval(of: .hour, for: now.addingTimeInterval(-7200))!.start
        let today = cal.startOfDay(for: now)
        let morning = cal.date(byAdding: .hour, value: sleepHours, to: today)!
        if now < morning { return (hourStart, morning) }
        let midnight = cal.date(byAdding: .day, value: 1, to: today)!
        return (hourStart, planEnd > midnight ? cal.date(byAdding: .hour, value: sleepHours, to: midnight)! : midnight)
    }

    static func layout(now: Date, blocks: [DayBlock], availableHeight: Double, cal: Calendar = .current) -> Result {
        let (ws, we) = window(now: now, planEnd: blocks.map(\.end).max() ?? now, cal: cal)
        let total = we.timeIntervalSince(ws)
        func sec(_ d: Date) -> Double { d.timeIntervalSince(ws) }

        var open: [(Double, Double)] = []  // task ranges plus margin, merged
        for b in blocks.sorted(by: { $0.start < $1.start }) {
            let r = (sec(b.start) - margin, sec(b.end) + margin)
            if let last = open.last, r.0 <= last.1 { open[open.count - 1].1 = max(last.1, r.1) } else { open.append(r) }
        }

        var bands: [(Double, Double)] = []
        var mid = cal.startOfDay(for: ws)
        while mid < we {
            var cur = max(sec(mid), 0)
            let hi = min(sec(cal.date(byAdding: .hour, value: sleepHours, to: mid)!), total)
            for o in open where o.1 > cur && o.0 < hi {
                if o.0 > cur { bands.append((cur, o.0)) }
                cur = max(cur, o.1)
            }
            if cur < hi { bands.append((cur, hi)) }
            mid = cal.date(byAdding: .day, value: 1, to: mid)!
        }
        bands = bands.filter { $0.1 - $0.0 >= minBand }

        var segs: [Segment] = []
        var cur = 0.0
        for b in bands {
            if b.0 > cur { segs.append(Segment(start: ws.addingTimeInterval(cur), end: ws.addingTimeInterval(b.0), collapsed: false)) }
            segs.append(Segment(start: ws.addingTimeInterval(b.0), end: ws.addingTimeInterval(b.1), collapsed: true))
            cur = b.1
        }
        if cur < total { segs.append(Segment(start: ws.addingTimeInterval(cur), end: we, collapsed: false)) }

        let hours = segs.filter { !$0.collapsed }.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) / 3600 }
        let fixed = Double(segs.filter(\.collapsed).count) * bandHeight
        let pph = hours > 0 ? min(max((availableHeight - fixed) / hours, 4), maxPointsPerHour) : maxPointsPerHour
        var r = Result(windowStart: ws, windowEnd: we, segments: segs, pointsPerHour: pph, height: fixed + hours * pph, labels: [])

        var labels: [Label] = []
        for s in segs where !s.collapsed {
            var t = s.start
            if cal.component(.minute, from: t) != 0 || cal.component(.second, from: t) != 0 {
                labels.append(Label(time: t, y: r.y(t)))
                t = cal.nextDate(after: t, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime) ?? s.end
            }
            while t < s.end { labels.append(Label(time: t, y: r.y(t))); t = t.addingTimeInterval(3600) }
        }
        var kept: [Label] = []
        for l in labels where kept.last.map({ l.y - $0.y >= 13 }) ?? true { kept.append(l) }
        r = Result(windowStart: ws, windowEnd: we, segments: segs, pointsPerHour: pph, height: r.height, labels: kept)
        return r
    }
}
