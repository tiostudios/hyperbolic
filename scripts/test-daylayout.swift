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

        // Stacking is back-to-back from the anchor.
        let q = DayLayout.stacked([("1", "a", 30), ("2", "b", 90), ("3", "c", 30)], from: at(13, 14, 50))
        assert(q.map(\.start) == [at(13, 14, 50), at(13, 15, 20), at(13, 16, 50)] && q.last!.end == at(13, 17, 20), "stack")

        // Late night: sleep collapses around the task, like the design (23:00 to 08:00).
        let n = DayLayout.layout(now: at(14, 1, 10), blocks: [block(at(14, 0, 40), at(14, 1, 40)), block(at(14, 1, 40), at(14, 2, 10))], availableHeight: 400, cal: cal)
        assert(n.windowStart == at(13, 23) && n.windowEnd == at(14, 8), "night window")
        assert(n.segments.map(\.collapsed) == [false, true, false, true], "band, task, band")
        assert(n.segments[1].end == at(14, 0, 30) && n.segments[3].start == at(14, 2, 20), "task keeps a 10 min margin")
        assert(n.height <= 400 + 0.001, "fits")
        assert(abs(n.y(n.windowEnd) - n.height) < 1e-6, "y(end) is height")

        // A plan crossing midnight in the evening reaches 08:00 and is flagged.
        let e = DayLayout.layout(now: at(13, 22), blocks: [block(at(13, 22), at(14, 0, 30))], availableHeight: 400, cal: cal)
        assert(e.windowEnd == at(14, 8), "window reaches morning")
        assert(DayLayout.endsPastMidnight(planEnd: at(14, 0, 30), now: at(13, 22), cal: cal), "past midnight")
        assert(!DayLayout.endsPastMidnight(planEnd: at(13, 17, 50), now: at(13, 14, 20), cal: cal), "evening plan is fine")
        assert(DayLayout.endsPastMidnight(planEnd: at(14, 2, 10), now: at(14, 1, 10), cal: cal), "after midnight, still flagged")
        print("daylayout ok")
    }
}
