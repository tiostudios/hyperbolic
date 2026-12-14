import SwiftUI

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

func clock(_ d: Date) -> String { String(format: "%02d:%02d", Calendar.current.component(.hour, from: d), Calendar.current.component(.minute, from: d)) }
private func gutter(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
    return String(format: "%d:%02d", c.hour ?? 0, c.minute ?? 0)
}
private func span(_ s: TimeInterval) -> String {
    let m = max(Int((s / 60).rounded()), 0)
    return m % 60 == 0 ? "\(m / 60)h" : m < 60 ? "\(m)m" : "\(m / 60)h \(m % 60)m"
}
private func band(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
    return c.minute == 0 ? String(format: "%02d", c.hour ?? 0) : String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
}

private struct DayPlan: View {
    let timerManager: IntervalTimerManager
    let now: Date
    private static let left = 50.0
    @State private var moving: (id: String, start: Date)?
    @State private var dragTop: Double?
    @State private var resizing: (id: String, minutes: Int)?
    @State private var resizeBase: (minutes: Int, pph: Double)?
    @State private var editing: String?
    @State private var draftNote = ""
    @State private var draft: Date?
    @State private var draftTitle = ""
    @State private var draftMinutes = 60
    @FocusState private var draftFocused: Bool
    @Environment(\.notchExpanded) private var open

    private var anchor: Date { timerManager.anchor(now: now) }

    private func blocks(moving: (id: String, start: Date)?) -> [DayBlock] {
        let t = timerManager
        var out: [DayBlock] = t.completedToday.compactMap { e in
            guard e.id != t.activeTaskId, e.actualSeconds > 0, let s = e.startedAt else { return nil }
            return DayBlock(id: e.id, title: e.task, start: s, end: s.addingTimeInterval(TimeInterval(e.actualSeconds)),
                            kind: e.finished ? .done : .notDone)
        }
        if let r = t.runWindow, let id = t.activeTaskId {
            let end = resizing?.id == id ? r.start.addingTimeInterval(TimeInterval((resizing?.minutes ?? 0) * 60)) : r.end
            out.append(DayBlock(id: id, title: t.taskName, start: r.start, end: end, kind: .running))
        }
        let q = t.queue.map { q in
            (q.id.uuidString, q.name, q.id.uuidString == resizing?.id ? resizing?.minutes ?? q.minutes : q.minutes, q.id.uuidString == moving?.id ? moving?.start : q.plannedStart)
        }
        return out + DayLayout.planned(q, from: anchor)
    }

    private func queued(_ id: String) -> QueueTask? { timerManager.queue.first { $0.id.uuidString == id } }

    private func dropAllowed(_ m: (id: String, start: Date)) -> Bool {
        guard let q = queued(m.id) else { return false }
        let pinned = Set(timerManager.queue.filter { $0.plannedStart != nil }.map(\.id.uuidString))
        return !DayLayout.hitsPin(start: m.start, minutes: q.minutes, except: m.id,
                                  pins: blocks(moving: nil).filter { pinned.contains($0.id) })
    }

    private func saveDraft(at d: Date) {
        if let id = editing, let q = queued(id) {
            timerManager.editQueued(q.id, name: draftTitle, minutes: draftMinutes, note: draftNote)
        } else if editing == nil {
            timerManager.addToQueue(name: draftTitle, minutes: draftMinutes, plannedStart: d)
        }
        draft = nil; editing = nil
    }

    private func closeEditor() { draft = nil; editing = nil }

    private func edit(_ b: DayBlock) {
        guard let q = queued(b.id) else { return }
        draftTitle = q.name; draftMinutes = q.minutes; draftNote = q.note
        editing = b.id; draft = b.start; draftFocused = true
    }

    private func resize(_ b: DayBlock, dy: Double, ended: Bool, pph: Double) {
        let base = resizeBase ?? (Int((b.end.timeIntervalSince(b.start) / 60).rounded()), pph)
        resizeBase = base
        let floor = b.kind == .running ? Int(ceil((now.timeIntervalSince(b.start) + 60) / 60)) : 5
        let m = DayLayout.resizedMinutes(base.minutes, dy: dy, pointsPerHour: base.pph, min: floor)
        guard ended else { resizing = (b.id, m); return }
        resizing = nil; resizeBase = nil
        guard m != base.minutes else { return }
        if b.kind == .running { timerManager.resizeRun(minutes: m) }
        else if let q = queued(b.id) { timerManager.editQueued(q.id, name: q.name, minutes: m, note: q.note) }
    }

    var body: some View {
        let all = blocks(moving: moving)
        let planEnd = all.filter { $0.kind == .running || $0.kind == .queued }.map(\.end).max()
        let lay = DayLayout.layout(now: now, blocks: all, availableHeight: 560 - 94 - 36)
        let earliest = DayLayout.snap(anchor, up: true)
        let lanes = DayLayout.lanes(all.filter { $0.kind != .queued })
        let nextUp = all.first { $0.kind == .queued }?.id
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Today's plan").font(.system(size: 20, weight: .bold))
                    Spacer()
                    Text("Drag to reorder").font(.system(size: 11)).foregroundStyle(Color(white: 0.45))
                }
                Text(planEnd.map { "Plan ends \(clock($0)) · \(all.filter { $0.kind == .queued }.count) queued · \(span($0.timeIntervalSince(now)))" }
                     ?? "Nothing planned · click the timeline to add a task")
                    .font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(planEnd.map { DayLayout.endsPastMidnight(planEnd: $0, now: now) } == true ? NotchTheme.warn : NotchTheme.dim)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .onTapGesture { closeEditor() }
            GeometryReader { geo in
                let w = geo.size.width - Self.left
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(Rectangle())
                        .frame(width: geo.size.width, height: lay.height)
                        .onTapGesture(coordinateSpace: .local) { p in
                            if draft != nil { closeEditor(); return }
                            let bottoms = all.filter { $0.kind == .queued || $0.kind == .running }.map { lay.y(min($0.end, lay.windowEnd)) - 1 }
                            if DayLayout.nearBottom(y: p.y, bottoms: bottoms) { return }
                            let d = lay.date(p.y)
                            guard d >= now else { return }
                            draftTitle = ""; draftMinutes = 60; editing = nil; draft = max(DayLayout.snap(d), earliest); draftFocused = true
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
                        Rectangle().fill(NotchTheme.accent).frame(width: geo.size.width - 40, height: 2).offset(x: 40, y: lay.y(now) - 1)
                    }
                    .allowsHitTesting(false)
                    ForEach(all.filter { $0.end > lay.windowStart && $0.start < lay.windowEnd }) { b in
                        let y0 = lay.y(max(b.start, lay.windowStart)), y1 = lay.y(min(b.end, lay.windowEnd))
                        let isMoving = moving?.id == b.id
                        let lane = lanes[b.id] ?? (0, 1)
                        let bw = w / Double(lane.count)
                        BlockView(block: b, now: now, height: max(y1 - y0 - 1, 3), width: bw - (lane.count > 1 ? 2 : 0),
                                  canStart: timerManager.phase == .idle, isNext: b.id == nextUp, resizing: resizing?.id == b.id) {
                            if let q = queued(b.id) { timerManager.startQueued(q) }
                        } remove: {
                            if let q = queued(b.id) { timerManager.removeFromQueue(id: q.id) }
                        } edit: {
                            edit(b)
                        }
                        .opacity(isMoving && moving.map(dropAllowed) == false ? 0.45 : 1)
                        .zIndex(isMoving ? 1 : 0)
                        .offset(x: Self.left + bw * Double(lane.lane), y: y0)
                        .simultaneousGesture(TapGesture().onEnded { if editing != b.id { closeEditor() } })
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
                    ForEach(all.filter { ($0.kind == .queued || $0.kind == .running) && $0.end > lay.windowStart && $0.start < lay.windowEnd }) { b in
                        let y0 = lay.y(max(b.start, lay.windowStart)), y1 = lay.y(min(b.end, lay.windowEnd))
                        let lane = lanes[b.id] ?? (0, 1)
                        let bw = w / Double(lane.count)
                        ResizeHandle(width: bw - (lane.count > 1 ? 2 : 0), cancel: { resizing = nil; resizeBase = nil }) { dy, ended in resize(b, dy: dy, ended: ended, pph: lay.pointsPerHour) }
                            .offset(x: Self.left + bw * Double(lane.lane), y: DayLayout.handleTop(blockTop: y0, bottom: y1 - 1))
                    }
                    Text(gutter(now)).font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.02, green: 0.08, blue: 0.05))
                        .frame(width: 40, height: 16).background(NotchTheme.accent, in: Capsule())
                        .offset(y: lay.y(now) - 8).allowsHitTesting(false)
                    if let d = draft {
                        editor(at: d).frame(width: w).offset(x: Self.left, y: min(lay.y(d), max(lay.height - (editing == nil ? 76 : 112), 0))).zIndex(2)
                    }
                }
                .coordinateSpace(.named("day"))
            }
            .frame(height: lay.height)
            .onChange(of: open) { _, o in if !o { closeEditor() } }
        }
    }

    private func editor(at d: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(editing == nil ? "Task at \(clock(d)), press Enter" : "Title, Enter saves, Esc cancels", text: $draftTitle).field()
                .focused($draftFocused)
                .onAppear { draftFocused = true }
                .onSubmit { saveDraft(at: d) }
                .onKeyPress(.escape) { closeEditor(); return .handled }
            if editing != nil {
                TextField("Note", text: $draftNote).field()
                    .onSubmit { saveDraft(at: d) }
                    .onKeyPress(.escape) { closeEditor(); return .handled }
            }
            if editing != nil { HStack(spacing: 4) {
                ForEach(IntervalTimerManager.durations + (IntervalTimerManager.durations.contains(draftMinutes) ? [] : [draftMinutes]), id: \.self) { m in
                    Button { draftMinutes = m; draftFocused = true } label: {
                        Text("\(m)m").font(.system(size: 11, weight: .semibold)).frame(width: 40, height: 22)
                            .foregroundStyle(m == draftMinutes ? Color(red: 0.02, green: 0.08, blue: 0.05) : Color(white: 0.8))
                            .background(m == draftMinutes ? NotchTheme.accent : Color(white: 0.12), in: Capsule())
                    }.buttonStyle(.plain)
                }
            } }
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
    let canStart: Bool
    let isNext: Bool
    let resizing: Bool
    let start: () -> Void
    let remove: () -> Void
    let edit: () -> Void
    @State private var hovering = false
    @State private var playHovering = false

    private var minutes: Int { Int((block.end.timeIntervalSince(block.start) / 60).rounded()) }

    private var range: String { "\(clock(block.start))–\(clock(block.end))" }
    private var fits: Bool { height >= 15 }
    private var tall: Bool { height >= 34 }
    private var left: String { "\(max(Int(block.end.timeIntervalSince(now) / 60), 0))m left" }
    private var ink: Color {
        switch block.kind {
        case .running: Color(red: 0.02, green: 0.08, blue: 0.05)
        case .done: Color(red: 0.02, green: 0.08, blue: 0.05)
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
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { if block.kind == .queued { edit() } }
        .contextMenu { if block.kind == .queued { Button("Delete", role: .destructive, action: remove) } }
        .accessibilityLabel(block.kind == .queued ? "\(block.title), drag to move, double-click to edit" : block.title)
    }

    @ViewBuilder private var shape: some View {
        let r = RoundedRectangle(cornerRadius: 6)
        switch block.kind {
        case .running: r.fill(NotchTheme.accent)
        case .done: r.fill(NotchTheme.accent)
        case .notDone: r.stroke(NotchTheme.warn.opacity(0.55), lineWidth: 1)
        case .queued: r.fill(Color(white: 0.055)).overlay(r.stroke(Color(white: 0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        }
    }

    @ViewBuilder private var inside: some View {
        switch block.kind {
        case .running where tall:
            VStack(alignment: .leading, spacing: 1) {
                MarqueeText(text: block.title, font: .system(size: 12, weight: .bold), active: hovering)
                Text("\(range) · \(left)").font(.system(size: 10, weight: .semibold)).lineLimit(1)
            }.foregroundStyle(ink).frame(maxWidth: .infinity, alignment: .leading)
        case .running:
            HStack(spacing: 4) {
                MarqueeText(text: block.title, font: .system(size: 11, weight: .bold), active: hovering)
                Text("· \(left)").font(.system(size: 10, weight: .semibold)).lineLimit(1).fixedSize()
            }.foregroundStyle(ink).frame(maxWidth: .infinity, alignment: .leading)
        case .queued:
            HStack(spacing: 6) {
                MarqueeText(text: block.title, font: .system(size: 11, weight: .semibold), active: hovering)
                Spacer(minLength: 4)
                if canStart && (hovering || isNext) {
                    Button(action: start) {
                        Image(systemName: "play.fill").font(.system(size: 8)).frame(width: 18, height: 14)
                            .foregroundStyle(Color(red: 0.02, green: 0.08, blue: 0.05))
                            .background(NotchTheme.accent, in: Capsule())
                            .brightness(playHovering ? 0.12 : 0)
                            .shadow(color: NotchTheme.accent.opacity(playHovering ? 0.7 : 0), radius: 4)
                            .scaleEffect(playHovering ? 1.15 : 1)
                            .frame(width: 26, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).highPriorityGesture(TapGesture().onEnded(start))
                    .onHover { playHovering = $0 }
                    .onDisappear { playHovering = false }
                    .pointerStyle(.link)
                    .animation(.easeOut(duration: 0.12), value: playHovering)
                    .help("Start now").accessibilityLabel("Start \(block.title) now")
                }
                Text(resizing ? "\(gutter(block.start))–\(gutter(block.end)) · \(minutes)m" : "\(gutter(block.start)) · \(minutes)m")
                    .font(.system(size: 10).monospacedDigit()).foregroundStyle(NotchTheme.dim).lineLimit(1).fixedSize()
                Text("⠿").font(.system(size: 12)).foregroundStyle(Color(white: playHovering ? 0.2 : 0.45))
            }.foregroundStyle(ink)
        default:
            HStack(spacing: 5) {
                if block.kind == .done { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)) }
                MarqueeText(text: block.title, font: .system(size: 11), active: hovering)
                Spacer(minLength: 4)
                Text("\(Int((block.end.timeIntervalSince(block.start) / 60).rounded()))m")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit()).lineLimit(1).fixedSize()
            }.foregroundStyle(ink)
        }
    }
}

private struct MarqueeText: View {
    let text: String
    let font: Font
    let active: Bool
    @State private var box = 0.0
    @State private var full = 0.0
    @State private var shift = 0.0

    var body: some View {
        let scrolls = active && full > box + 1
        Text(text).font(font).lineLimit(1).fixedSize(horizontal: scrolls, vertical: false)
            .offset(x: scrolls ? shift : 0)
            .frame(width: scrolls ? box : nil, alignment: .leading)
            .clipped()
            .onGeometryChange(for: Double.self) { $0.size.width } action: { box = $0 }
            .background(alignment: .leading) {
                Text(text).font(font).fixedSize().hidden()
                    .onGeometryChange(for: Double.self) { $0.size.width } action: { full = $0 }
            }
            .task(id: scrolls) {
                shift = 0
                guard scrolls else { return }
                let distance = full - box
                let glide = max(distance / 40, 0.6)
                do {
                    while true {
                        try await Task.sleep(for: .seconds(0.7))
                        withAnimation(.linear(duration: glide)) { shift = -distance }
                        try await Task.sleep(for: .seconds(glide + 1.2))
                        withAnimation(.easeInOut(duration: 0.35)) { shift = 0 }
                        try await Task.sleep(for: .seconds(0.35))
                    }
                } catch {}
            }
    }
}

private struct ResizeHandle: View {
    let width: Double
    let cancel: () -> Void
    let resize: (Double, Bool) -> Void
    @State private var hovering = false
    @GestureState private var dragging = false

    var body: some View {
        Color.clear.frame(width: width, height: DayLayout.handleHeight).contentShape(Rectangle())
            .overlay { Capsule().fill(Color.white.opacity(hovering ? 0.5 : 0)).frame(width: 24, height: 3) }
            .onHover { hovering = $0 }
            .pointerStyle(.rowResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("day"))
                .updating($dragging) { _, d, _ in d = true }
                .onChanged { resize($0.translation.height, false) }
                .onEnded { resize($0.translation.height, true) })
            .onChange(of: dragging) { _, on in if !on { cancel() } }
    }
}
