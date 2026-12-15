import Foundation

struct DayBlock: Identifiable, Equatable {
    enum Kind { case done, notDone, running, queued }
    let id: String
    let title: String
    let start: Date
    let end: Date
    let kind: Kind
}

enum DayLayout {
    static let bandHeight = 16.0
    static let pointsPerHour = 240.0
    static let sleepHours = 8
    static let margin: TimeInterval = 600
    static let minBand: TimeInterval = 900
    static let minBlockSeconds: TimeInterval = 300
    static let minBlockHeight = minBlockSeconds / 3600 * pointsPerHour

    struct Segment: Equatable { let start: Date; let end: Date; let collapsed: Bool }
    struct Label: Equatable { let time: Date; let y: Double }
    struct DayPart: Equatable {
        enum Kind { case meal, work, evening }
        let name: String
        let kind: Kind
        let startHour: Int
        let endHour: Int
    }
    struct PartSpan: Equatable { let part: DayPart; let top: Double; let bottom: Double }

    static let dayParts = [
        DayPart(name: "Breakfast", kind: .meal, startHour: 8, endHour: 9),
        DayPart(name: "Morning", kind: .work, startHour: 9, endHour: 12),
        DayPart(name: "Lunch", kind: .meal, startHour: 12, endHour: 14),
        DayPart(name: "Afternoon", kind: .work, startHour: 14, endHour: 18),
        DayPart(name: "Dinner", kind: .meal, startHour: 18, endHour: 20),
        DayPart(name: "Evening", kind: .evening, startHour: 20, endHour: 24),
    ]

    static func status(now: Date, cal: Calendar = .current) -> String {
        let today = cal.startOfDay(for: now)
        func at(_ hour: Int, _ day: Date = today) -> Date { cal.date(byAdding: .hour, value: hour, to: day)! }
        func title(_ p: DayPart) -> String { p.kind == .work ? "\(p.name) block" : p.name }
        let next = dayParts.first { at($0.startHour) > now }.map { ($0, at($0.startHour)) }
            ?? (dayParts[0], at(dayParts[0].startHour, cal.date(byAdding: .day, value: 1, to: today)!))
        let c = cal.dateComponents([.hour, .minute], from: next.1)
        let tail = "next: \(title(next.0)) \(String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0))"
        guard let cur = dayParts.first(where: { at($0.startHour) <= now && now < at($0.endHour) }) else { return "Night · \(tail)" }
        return "\(title(cur)) · \(Int(at(cur.endHour).timeIntervalSince(now) / 60))m left · \(tail)"
    }

    struct Result {
        let windowStart: Date
        let windowEnd: Date
        let segments: [Segment]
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

        func date(_ y: Double) -> Date {
            var top = 0.0
            for s in segments {
                let h = s.collapsed ? bandHeight : s.end.timeIntervalSince(s.start) / 3600 * pointsPerHour
                if y < top + h { return s.start.addingTimeInterval(s.end.timeIntervalSince(s.start) * max(y - top, 0) / h) }
                top += h
            }
            return windowEnd
        }

        func parts(cal: Calendar = .current) -> [PartSpan] {
            var out: [PartSpan] = []
            var day = cal.startOfDay(for: windowStart)
            while day < windowEnd {
                for p in DayLayout.dayParts {
                    let ps = cal.date(byAdding: .hour, value: p.startHour, to: day)!
                    let pe = cal.date(byAdding: .hour, value: p.endHour, to: day)!
                    for s in segments where !s.collapsed && max(ps, s.start) < min(pe, s.end) {
                        out.append(PartSpan(part: p, top: y(max(ps, s.start)), bottom: y(min(pe, s.end))))
                    }
                }
                day = cal.date(byAdding: .day, value: 1, to: day)!
            }
            return out
        }

        func span(_ b: DayBlock) -> (top: Double, bottom: Double)? {
            guard b.end > windowStart && b.start < windowEnd else { return nil }
            let top = y(max(b.start, windowStart))
            return (top, max(y(min(b.end, windowEnd)), top + minBlockHeight))
        }
    }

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

    static func nextId(_ queue: [(id: String, title: String, minutes: Int, at: Date?)], from: Date) -> String? {
        planned(queue, from: from).first?.id
    }

    static func pushedPins(_ blocks: [(id: String, start: Date, minutes: Int, pinned: Bool)]) -> [String: Date] {
        var moved: [String: Date] = [:], prevEnd = Date.distantPast
        for b in blocks {
            var s = b.start
            if b.pinned { if s < prevEnd { s = snap(prevEnd, up: true); moved[b.id] = s } } else { s = max(s, prevEnd) }
            prevEnd = s.addingTimeInterval(TimeInterval(b.minutes * 60))
        }
        return moved
    }

    static func lanes(_ blocks: [DayBlock]) -> [String: (lane: Int, count: Int)] {
        var out: [String: (lane: Int, count: Int)] = [:]
        var cluster: [(id: String, lane: Int)] = [], laneEnds: [Date] = [], clusterEnd = Date.distantPast
        func flush() { for c in cluster { out[c.id] = (c.lane, laneEnds.count) }; cluster = []; laneEnds = [] }
        for b in blocks.sorted(by: { $0.start < $1.start }) {
            if b.start >= clusterEnd { flush() }
            let lane = laneEnds.firstIndex { $0 <= b.start } ?? laneEnds.count
            let end = max(b.end, b.start.addingTimeInterval(minBlockSeconds))
            if lane == laneEnds.count { laneEnds.append(end) } else { laneEnds[lane] = end }
            cluster.append((b.id, lane)); clusterEnd = max(clusterEnd, end)
        }
        flush()
        return out
    }

    static func anchor(now: Date, runEnd: Date?, finishedEnds: [Date]) -> Date {
        ([runEnd ?? snap(now, up: true), now] + finishedEnds).max()!
    }

    static func pushedQueue(_ queue: [(id: String, title: String, minutes: Int, at: Date?)], from: Date) -> [String: Date] {
        let pins = Dictionary(queue.map { ($0.id, $0.at) }, uniquingKeysWith: { a, _ in a })
        let mins = Dictionary(queue.map { ($0.id, $0.minutes) }, uniquingKeysWith: { a, _ in a })
        var blocks: [(id: String, start: Date, minutes: Int, pinned: Bool)] = [("", from, 0, false)]
        for b in planned(queue, from: from) {
            let at = pins[b.id] ?? nil
            blocks.append((b.id, at ?? b.start, mins[b.id] ?? 0, at != nil))
        }
        return pushedPins(blocks)
    }

    static func snap(_ d: Date, up: Bool = false) -> Date {
        let n = d.timeIntervalSinceReferenceDate / 300
        return Date(timeIntervalSinceReferenceDate: (up ? n.rounded(.up) : n.rounded()) * 300)
    }

    static func dropStart(_ d: Date, minutes: Int, earliest: Date, windowEnd: Date) -> Date {
        max(min(snap(d), windowEnd.addingTimeInterval(-TimeInterval(minutes * 60))), earliest)
    }

    static func resizedMinutes(_ minutes: Int, dy: Double, pointsPerHour: Double, min floor: Int = 5) -> Int {
        max(Int(((Double(minutes) + dy / pointsPerHour * 60) / 5).rounded()) * 5, floor)
    }

    static let handleHeight = 10.0, handleReach = 10.0, handleClearance = 60.0
    static func handleTop(bottom: Double) -> Double { bottom - handleHeight / 2 }
    static func nearBottom(y: Double, bottoms: [Double]) -> Bool { bottoms.contains { y >= $0 - handleHeight / 2 && y <= $0 + handleReach } }

    static func dropped(_ queue: [(id: String, title: String, minutes: Int, at: Date?)], moving id: String, to start: Date, from: Date) -> [String: Date] {
        guard let minutes = queue.first(where: { $0.id == id })?.minutes else { return [:] }
        let stored = Dictionary(queue.map { ($0.id, $0.at) }, uniquingKeysWith: { a, _ in a })
        let mins = Dictionary(queue.map { ($0.id, $0.minutes) }, uniquingKeysWith: { a, _ in a })
        let affected = planned(queue.filter { $0.id != id }, from: from).filter { (stored[$0.id] ?? nil) != nil && $0.end > start }
        let pushed = pushedPins([(id, start, minutes, false)] + affected.map { ($0.id, $0.start, mins[$0.id] ?? 0, true) })
        var out = [id: start]
        for b in affected { out[b.id] = pushed[b.id] ?? b.start }
        return out.filter { $0.value != (stored[$0.key] ?? nil) }
    }

    static func window(now: Date, cal: Calendar = .current) -> (Date, Date) {
        let hourStart = cal.dateInterval(of: .hour, for: now.addingTimeInterval(-7200))!.start
        let today = cal.startOfDay(for: now)
        let morning = cal.date(byAdding: .hour, value: sleepHours, to: today)!
        if now < morning { return (hourStart, morning) }
        let midnight = cal.date(byAdding: .day, value: 1, to: today)!
        return (hourStart, cal.date(byAdding: .hour, value: sleepHours, to: midnight)!)
    }

    static func layout(now: Date, blocks: [DayBlock], cal: Calendar = .current) -> Result {
        let (ws, we) = window(now: now, cal: cal)
        let total = we.timeIntervalSince(ws)
        func sec(_ d: Date) -> Double { d.timeIntervalSince(ws) }

        var open: [(Double, Double)] = []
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
        var r = Result(windowStart: ws, windowEnd: we, segments: segs, height: fixed + hours * pointsPerHour, labels: [])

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
        r = Result(windowStart: ws, windowEnd: we, segments: segs, height: r.height, labels: kept)
        return r
    }
}
