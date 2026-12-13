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
    }

    /// Back-to-back from `from`, in queue order.
    static func stacked(_ queue: [(id: String, title: String, minutes: Int)], from: Date) -> [DayBlock] {
        var t = from
        return queue.map { q in
            let end = t.addingTimeInterval(TimeInterval(q.minutes * 60))
            defer { t = end }
            return DayBlock(id: q.id, title: q.title, start: t, end: end, kind: .queued)
        }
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
