import SwiftUI

/// Queue tab: the day as one vertical timeline (no scrolling; the hour scale fits the fixed panel).
/// Click an empty future spot to add a task there; drag a queued block to pin it to a time.
struct DayTimelineView: View {
    @Bindable var timerManager: IntervalTimerManager

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            DayPlan(timerManager: timerManager, now: ctx.date)
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { timerManager.refreshCompleted() }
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
    /// The block being dragged and where it would land.
    @State private var moving: (id: String, start: Date)?
    @State private var dragTop: Double?
    /// Inline add: the clicked time, title and length.
    @State private var draft: Date?
    @State private var draftTitle = ""
    @State private var draftMinutes = 30
    @FocusState private var draftFocused: Bool

    /// Earliest a queued task can start: now, or the running task's end.
    private var anchor: Date { max(timerManager.runWindow?.end ?? now, now) }

    private func blocks(moving: (id: String, start: Date)?) -> [DayBlock] {
        let t = timerManager
        // A stopped (paused) task is over for the day: it shows as not done at its real time.
        var out: [DayBlock] = t.completedToday.compactMap { e in
            guard e.id != t.activeTaskId, e.actualSeconds > 0, let s = e.startedAt else { return nil }
            return DayBlock(id: e.id, title: e.task, start: s, end: s.addingTimeInterval(TimeInterval(e.actualSeconds)),
                            kind: e.finished ? .done : .notDone)
        }
        if let r = t.runWindow, let id = t.activeTaskId {
            out.append(DayBlock(id: id, title: t.taskName, start: r.start, end: r.end, kind: .running))
        }
        let q = t.queue.map { q in
            (q.id.uuidString, q.name, q.minutes, q.id.uuidString == moving?.id ? moving?.start : q.plannedStart)
        }
        return out + DayLayout.planned(q, from: anchor)
    }

    private func queued(_ id: String) -> QueueTask? { timerManager.queue.first { $0.id.uuidString == id } }

    /// Drop is refused onto another pinned task; the block then snaps back.
    private func dropAllowed(_ m: (id: String, start: Date)) -> Bool {
        guard let q = queued(m.id) else { return false }
        let pinned = Set(timerManager.queue.filter { $0.plannedStart != nil }.map(\.id.uuidString))
        return !DayLayout.hitsPin(start: m.start, minutes: q.minutes, except: m.id,
                                  pins: blocks(moving: nil).filter { pinned.contains($0.id) })
    }

    private func saveDraft(at d: Date) {
        timerManager.addToQueue(name: draftTitle, minutes: draftMinutes, plannedStart: d)
        draft = nil
    }

    var body: some View {
        let all = blocks(moving: moving)
        let planEnd = all.filter { $0.kind == .running || $0.kind == .queued }.map(\.end).max()
        let lay = DayLayout.layout(now: now, blocks: all, availableHeight: 560 - 94)
        let earliest = DayLayout.snap(anchor, up: true)
        VStack(alignment: .leading, spacing: 8) {
            Text(planEnd.map { "Plan ends \(clock($0))" } ?? "Nothing planned · click the timeline to add a task")
                .font(.system(size: 11))
                .foregroundStyle(planEnd.map { DayLayout.endsPastMidnight(planEnd: $0, now: now) } == true ? NotchTheme.warn : NotchTheme.dim)
            GeometryReader { geo in
                let w = geo.size.width - Self.left
                ZStack(alignment: .topLeading) {
                    // Empty-spot click (future only) opens the inline editor there.
                    Color.clear.contentShape(Rectangle())
                        .frame(width: geo.size.width, height: lay.height)
                        .onTapGesture(coordinateSpace: .local) { p in
                            let d = lay.date(p.y)
                            guard d >= now else { draft = nil; return }
                            draftTitle = ""; draft = max(DayLayout.snap(d), earliest); draftFocused = true
                        }
                    Group {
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
                        // Under the blocks so it never draws across the running block's text.
                        Rectangle().fill(NotchTheme.accent).frame(width: geo.size.width - 40, height: 2).offset(x: 40, y: lay.y(now) - 1)
                    }
                    .allowsHitTesting(false)
                    ForEach(all.filter { $0.end > lay.windowStart && $0.start < lay.windowEnd }) { b in
                        let y0 = lay.y(max(b.start, lay.windowStart)), y1 = lay.y(min(b.end, lay.windowEnd))
                        let isMoving = moving?.id == b.id
                        BlockView(block: b, now: now, height: max(y1 - y0 - 1, 3), width: w) {
                            if let q = queued(b.id) { timerManager.startQueued(q) }
                        } remove: {
                            if let q = queued(b.id) { timerManager.removeFromQueue(id: q.id) }
                        }
                        .opacity(isMoving && moving.map(dropAllowed) == false ? 0.45 : 1)
                        .zIndex(isMoving ? 1 : 0)
                        .offset(x: Self.left, y: y0)
                        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("day"))
                            .onChanged { v in
                                guard b.kind == .queued, queued(b.id)?.taskId != nil else { return }
                                let top = dragTop ?? y0
                                dragTop = top
                                moving = (b.id, max(DayLayout.snap(lay.date(top + v.translation.height)), earliest))
                            }
                            .onEnded { _ in
                                if let m = moving, dropAllowed(m), let q = queued(m.id) { timerManager.plan(q.id, at: m.start) }
                                moving = nil; dragTop = nil
                            })
                    }
                    Text(gutter(now)).font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.02, green: 0.08, blue: 0.05))
                        .frame(width: 40, height: 16).background(NotchTheme.accent, in: Capsule())
                        .offset(y: lay.y(now) - 8).allowsHitTesting(false)
                    if let d = draft {
                        editor(at: d).frame(width: w).offset(x: Self.left, y: min(lay.y(d), max(lay.height - 76, 0))).zIndex(2)
                    }
                }
                .coordinateSpace(.named("day"))
            }
            .frame(height: lay.height)
        }
    }

    private func editor(at d: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Task at \(clock(d)), press Enter", text: $draftTitle).field()
                .focused($draftFocused)
                .onAppear { draftFocused = true }
                .onSubmit { saveDraft(at: d) }
                .onKeyPress(.escape) { draft = nil; return .handled }
            HStack(spacing: 4) {
                ForEach(IntervalTimerManager.durations, id: \.self) { m in
                    Button { draftMinutes = m; draftFocused = true } label: {
                        Text("\(m)m").font(.system(size: 11, weight: .semibold)).frame(width: 40, height: 22)
                            .foregroundStyle(m == draftMinutes ? Color(red: 0.02, green: 0.08, blue: 0.05) : Color(white: 0.8))
                            .background(m == draftMinutes ? NotchTheme.accent : Color(white: 0.12), in: Capsule())
                    }.buttonStyle(.plain)
                }
            }
        }
        .padding(4)
        .background(Color(white: 0.04), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(NotchTheme.accent.opacity(0.5), lineWidth: 1))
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
    /// Room for title + subtitle (12pt + 10pt lines plus a little air); below this the block uses one line.
    private var tall: Bool { height >= 34 }
    private var left: String { "\(max(Int(block.end.timeIntervalSince(now) / 60), 0))m left" }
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
            .clipShape(RoundedRectangle(cornerRadius: 6))
            if !fits { Text(block.title).font(.system(size: 10)).foregroundStyle(ink).lineLimit(1).fixedSize() }
        }
        .contentShape(Rectangle())
        .onTapGesture { if block.kind == .queued { start() } }
        .contextMenu { if block.kind == .queued { Button("Delete", role: .destructive, action: remove) } }
        .accessibilityLabel(block.kind == .queued ? "Start \(block.title) now, drag to move" : block.title)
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
        case .running where tall:
            VStack(alignment: .leading, spacing: 1) {
                Text(block.title).font(.system(size: 12, weight: .bold)).lineLimit(1)
                Text("\(range) · \(left)").font(.system(size: 10, weight: .semibold)).lineLimit(1)
            }.foregroundStyle(ink).frame(maxWidth: .infinity, alignment: .leading)
        case .running:
            HStack(spacing: 4) {
                Text(block.title).font(.system(size: 11, weight: .bold)).lineLimit(1)
                Text("· \(left)").font(.system(size: 10, weight: .semibold)).lineLimit(1).fixedSize()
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
