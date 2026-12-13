import SwiftUI

/// Queue tab: the day as one vertical timeline (no scrolling; the hour scale fits the fixed panel).
struct DayTimelineView: View {
    @Bindable var timerManager: IntervalTimerManager

    var body: some View {
        let t = timerManager
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("Add a task, press Enter", text: $timerManager.newQueueName).field()
                    .onSubmit { t.addFromQueueField() }
                Button {
                    let d = IntervalTimerManager.durations
                    t.newQueueMinutes = d[((d.firstIndex(of: t.newQueueMinutes) ?? -1) + 1) % d.count]
                } label: {
                    Text("\(t.newQueueMinutes)m").font(.system(size: 13, weight: .semibold))
                        .frame(width: 52, height: 38)
                        .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(white: 0.2), lineWidth: 1))
                }.buttonStyle(.plain).help("Tap to change the duration")
            }
            TimelineView(.everyMinute) { ctx in
                DayPlan(timerManager: t, now: ctx.date)
            }
            Spacer(minLength: 0)
            if !t.pausedToday.isEmpty { parked }
        }
        .padding(16)
        .onAppear { t.refreshCompleted() }
    }

    private var parked: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(timerManager.pausedToday) { e in
                    Button { timerManager.resume(e) } label: {
                        Label("\(e.task) · \(max(e.remainingMinutes, 5))m", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            .padding(.horizontal, 10).frame(height: 28)
                            .foregroundStyle(NotchTheme.accent)
                            .background(NotchTheme.accent.opacity(0.12), in: Capsule())
                            .overlay(Capsule().stroke(NotchTheme.accent.opacity(0.35), lineWidth: 1))
                    }
                    .buttonStyle(.plain).help("Resume")
                    .contextMenu { Button("Delete", role: .destructive) { timerManager.deleteCompleted(entry: e) } }
                }
            }
        }
    }
}

private func clock(_ d: Date) -> String { d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute()) }
private func gutter(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
    return String(format: "%d:%02d", c.hour ?? 0, c.minute ?? 0)
}
private func band(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
    return c.minute == 0 ? String(format: "%02d", c.hour ?? 0) : String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
}

private struct DayPlan: View {
    let timerManager: IntervalTimerManager
    let now: Date
    private static let left = 50.0

    private var blocks: [DayBlock] {
        let t = timerManager
        var out: [DayBlock] = t.completedToday.compactMap { e in
            guard !e.isPaused, e.id != t.activeTaskId, e.actualSeconds > 0, let s = e.startedAt else { return nil }
            return DayBlock(id: e.id, title: e.task, start: s, end: s.addingTimeInterval(TimeInterval(e.actualSeconds)),
                            kind: e.finished ? .done : .notDone)
        }
        var cursor = now
        if let r = t.runWindow, let id = t.activeTaskId {
            out.append(DayBlock(id: id, title: t.taskName, start: r.start, end: r.end, kind: .running))
            cursor = max(r.end, now)
        }
        return out + DayLayout.stacked(t.queue.map { ($0.id.uuidString, $0.name, $0.minutes) }, from: cursor)
    }

    var body: some View {
        let all = blocks
        let planEnd = all.filter { $0.kind == .running || $0.kind == .queued }.map(\.end).max()
        let lay = DayLayout.layout(now: now, blocks: all, availableHeight: 560 - 140 - (timerManager.pausedToday.isEmpty ? 0 : 36))
        VStack(alignment: .leading, spacing: 8) {
            Text(planEnd.map { "Plan ends \(clock($0))" } ?? "Nothing planned")
                .font(.system(size: 11))
                .foregroundStyle(planEnd.map { DayLayout.endsPastMidnight(planEnd: $0, now: now) } == true ? NotchTheme.warn : NotchTheme.dim)
            GeometryReader { geo in
                let w = geo.size.width - Self.left
                ZStack(alignment: .topLeading) {
                    ForEach(lay.labels, id: \.time) { l in
                        Text(gutter(l.time)).font(.system(size: 10).monospacedDigit()).foregroundStyle(NotchTheme.dim)
                            .frame(width: 40, alignment: .trailing).offset(y: l.y - 6)
                        Rectangle().fill(Color.white.opacity(0.07)).frame(width: w, height: 1).offset(x: Self.left, y: l.y)
                    }
                    ForEach(lay.segments.filter(\.collapsed), id: \.start) { s in
                        HStack(spacing: 5) {
                            Image(systemName: "moon.fill").font(.system(size: 8))
                            Text("Sleep · \(band(s.start))–\(band(s.end))").font(.system(size: 10))
                        }
                        .foregroundStyle(Color(white: 0.56)).padding(.leading, 8)
                        .frame(width: geo.size.width, height: DayLayout.bandHeight, alignment: .leading)
                        .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 4))
                        .offset(y: lay.y(s.start))
                    }
                    ForEach(all.filter { $0.end > lay.windowStart && $0.start < lay.windowEnd }) { b in
                        let y0 = lay.y(max(b.start, lay.windowStart)), y1 = lay.y(min(b.end, lay.windowEnd))
                        BlockView(block: b, now: now, height: max(y1 - y0 - 1, 3), width: w) {
                            if let q = timerManager.queue.first(where: { $0.id.uuidString == b.id }) { timerManager.startQueued(q) }
                        } remove: {
                            if let q = timerManager.queue.first(where: { $0.id.uuidString == b.id }) { timerManager.removeFromQueue(id: q.id) }
                        }
                        .offset(x: Self.left, y: y0)
                    }
                    let ny = lay.y(now)
                    Rectangle().fill(NotchTheme.accent).frame(width: geo.size.width - 40, height: 2).offset(x: 40, y: ny - 1).allowsHitTesting(false)
                    Text(gutter(now)).font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.02, green: 0.08, blue: 0.05))
                        .frame(width: 40, height: 16).background(NotchTheme.accent, in: Capsule())
                        .offset(y: ny - 8).allowsHitTesting(false)
                }
            }
            .frame(height: lay.height)
        }
    }
}

private struct BlockView: View {
    let block: DayBlock
    let now: Date
    let height: Double
    let width: Double
    let start: () -> Void
    let remove: () -> Void

    private var range: String { "\(clock(block.start))–\(clock(block.end))" }
    private var fits: Bool { height >= 15 }
    private var tall: Bool { height >= 30 }
    private var ink: Color {
        switch block.kind {
        case .running: Color(red: 0.02, green: 0.08, blue: 0.05)
        case .done: NotchTheme.accent.opacity(0.85)
        case .notDone: NotchTheme.warn.opacity(0.8)
        case .queued: Color(white: 0.93)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                shape
                if fits { inside.padding(.horizontal, 8) }
            }
            .frame(width: fits ? width : 26, height: height)
            if !fits { Text(block.title).font(.system(size: 10)).foregroundStyle(ink).lineLimit(1).fixedSize() }
        }
        .contentShape(Rectangle())
        .onTapGesture { if block.kind == .queued { start() } }
        .contextMenu { if block.kind == .queued { Button("Remove", role: .destructive, action: remove) } }
        .accessibilityLabel(block.kind == .queued ? "Start \(block.title) now" : block.title)
    }

    @ViewBuilder private var shape: some View {
        let r = RoundedRectangle(cornerRadius: 6)
        switch block.kind {
        case .running: r.fill(NotchTheme.accent)
        case .done: r.fill(NotchTheme.accent.opacity(0.16))
        case .notDone: r.stroke(NotchTheme.warn.opacity(0.55), lineWidth: 1)
        case .queued: r.fill(Color(white: 0.055)).overlay(r.stroke(Color(white: 0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        }
    }

    @ViewBuilder private var inside: some View {
        switch block.kind {
        case .running:
            VStack(alignment: .leading, spacing: 0) {
                Text(block.title).font(.system(size: 12, weight: .bold)).lineLimit(1)
                if tall { Text("\(range) · \(max(Int(block.end.timeIntervalSince(now) / 60), 0))m left").font(.system(size: 10, weight: .semibold)).lineLimit(1) }
            }.foregroundStyle(ink).frame(maxWidth: .infinity, alignment: .leading)
        case .queued where tall:
            VStack(alignment: .leading, spacing: 0) {
                Text(block.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(range).font(.system(size: 10)).foregroundStyle(NotchTheme.dim)
            }.foregroundStyle(ink).frame(maxWidth: .infinity, alignment: .leading)
        default:
            HStack(spacing: 5) {
                if block.kind == .done { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)) }
                Text(block.title).font(.system(size: 11)).lineLimit(1)
                Spacer(minLength: 4)
                if block.kind == .queued { Text(clock(block.start)).font(.system(size: 10)).foregroundStyle(NotchTheme.dim) }
            }.foregroundStyle(ink)
        }
    }
}
