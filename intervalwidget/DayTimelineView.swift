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
private func band(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
    return c.minute == 0 ? String(format: "%02d", c.hour ?? 0) : String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
}

private func partColor(_ k: DayLayout.DayPart.Kind) -> Color {
    switch k {
    case .meal: Color(red: 1, green: 0.62, blue: 0.30)
    case .work: NotchTheme.accent
    case .evening: Color(red: 0.50, green: 0.66, blue: 1)
    }
}

private struct DayPlan: View {
    let timerManager: IntervalTimerManager
    let now: Date
    private static let left = 62.0
    private static let hourX = 22.0
    private static let settle = Animation.spring(duration: 0.28, bounce: 0.15)
    @State private var moving: (id: String, start: Date)?
    @State private var dragPointer: (id: String, grab: Double, y: Double)?
    @State private var dragCancelled = false
    @State private var edge = 0.0
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var visible = CGRect.zero
    @State private var resizing: (id: String, minutes: Int)?
    @State private var resizeBase: Int?
    @State private var editing: String?
    @State private var draftNote = ""
    @State private var draft: Date?
    @State private var draftTitle = ""
    @State private var draftMinutes = IntervalTimerManager.defaultTaskMinutes
    @FocusState private var draftFocused: Bool
    @Environment(\.notchExpanded) private var open

    private var anchor: Date { timerManager.anchor(now: now) }

    private func blocks(moves: [String: Date]) -> [DayBlock] {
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
            (q.id.uuidString, q.name, q.id.uuidString == resizing?.id ? resizing?.minutes ?? q.minutes : q.minutes, moves[q.id.uuidString] ?? q.plannedStart)
        }
        return out + DayLayout.planned(q, from: anchor)
    }

    private func queued(_ id: String) -> QueueTask? { timerManager.queue.first { $0.id.uuidString == id } }

    private func dropMoves(_ m: (id: String, start: Date)?) -> [String: Date] {
        guard let m else { return [:] }
        return DayLayout.dropped(timerManager.queue.map { ($0.id.uuidString, $0.name, $0.minutes, $0.plannedStart) }, moving: m.id, to: m.start, from: anchor)
    }

    private func endDrag(commit: Bool) {
        let moves = commit ? dropMoves(moving) : [:]
        withAnimation(Self.settle) {
            for (id, start) in moves { if let q = queued(id) { timerManager.plan(q.id, at: start) } }
            moving = nil; dragPointer = nil
        }
        edge = 0
    }

    private func cancelOnEscape() async {
        guard dragPointer != nil else { return }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard e.keyCode == 53 else { return e }
            dragCancelled = true
            endDrag(commit: false)
            return nil
        }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
        if let monitor { NSEvent.removeMonitor(monitor) }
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

    private func resize(_ b: DayBlock, dy: Double, ended: Bool) {
        let base = resizeBase ?? Int((b.end.timeIntervalSince(b.start) / 60).rounded())
        resizeBase = base
        let floor = b.kind == .running ? Int(ceil((now.timeIntervalSince(b.start) + 60) / 60)) : 5
        let m = DayLayout.resizedMinutes(base, dy: dy, pointsPerHour: DayLayout.pointsPerHour, min: floor)
        guard ended else { resizing = (b.id, m); return }
        resizing = nil; resizeBase = nil
        guard m != base else { return }
        if b.kind == .running { timerManager.resizeRun(minutes: m) }
        else if let q = queued(b.id) { timerManager.editQueued(q.id, name: q.name, minutes: m, note: q.note) }
    }

    private func drag(to y: Double, lay: DayLayout.Result, earliest: Date) {
        guard let d = dragPointer, let q = queued(d.id) else { return }
        dragPointer = (d.id, d.grab, y)
        moving = (d.id, DayLayout.dropStart(lay.date(y - d.grab), minutes: q.minutes, earliest: earliest, windowEnd: lay.windowEnd))
        edge = y < visible.minY + 24 ? -1 : y > visible.maxY - 24 ? 1 : 0
    }

    private func autoScroll(lay: DayLayout.Result, earliest: Date) async {
        while !Task.isCancelled, edge != 0, let d = dragPointer {
            let top = min(max(visible.minY + edge * 8, 0), max(lay.height - visible.height, 0))
            let delta = top - visible.minY
            if delta != 0 {
                scroll.scrollTo(y: top)
                visible.origin.y = top
                drag(to: d.y + delta, lay: lay, earliest: earliest)
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    private func scrollToNow(_ lay: DayLayout.Result) { scroll.scrollTo(y: max(lay.y(now) - 40, 0)) }

    var body: some View {
        let all = blocks(moves: dropMoves(moving))
        let hasPlan = all.contains { $0.kind == .running || $0.kind == .queued }
        let lay = DayLayout.layout(now: now, blocks: all)
        let earliest = DayLayout.snap(anchor, up: true)
        let lanes = DayLayout.lanes(all.filter { $0.kind != .queued })
        let nextUp = all.first { $0.kind == .queued }?.id
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Today's plan").font(.system(size: 20, weight: .bold))
                Text(DayLayout.status(now: now)).font(.system(size: 11, weight: .medium).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(NotchTheme.dim)
                if !hasPlan {
                    Text("Nothing planned · click the timeline to add a task")
                        .font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(NotchTheme.dim)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .onTapGesture { closeEditor() }
            ScrollView(.vertical) { GeometryReader { geo in
                let w = geo.size.width - Self.left
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(Rectangle())
                        .frame(width: geo.size.width, height: lay.height)
                        .onTapGesture(coordinateSpace: .local) { p in
                            if draft != nil { closeEditor(); return }
                            let bottoms = all.filter { $0.kind == .queued || $0.kind == .running }.compactMap { lay.span($0).map { $0.bottom - 1 } }
                            if DayLayout.nearBottom(y: p.y, bottoms: bottoms) { return }
                            let d = lay.date(p.y)
                            guard d >= now else { return }
                            draftTitle = ""; draftMinutes = IntervalTimerManager.defaultTaskMinutes; editing = nil; draft = DayLayout.dropStart(d, minutes: IntervalTimerManager.defaultTaskMinutes, earliest: earliest, windowEnd: lay.windowEnd); draftFocused = true
                        }
                    Group {
                        ForEach(lay.parts(), id: \.top) { s in
                            let lo = visible.height > 0 ? max(s.top, visible.minY) : s.top
                            let hi = visible.height > 0 ? min(s.bottom, visible.maxY) : s.bottom
                            RoundedRectangle(cornerRadius: 2).fill(partColor(s.part.kind).opacity(0.55))
                                .frame(width: 4, height: max(s.bottom - s.top - 2, 1)).offset(y: s.top + 1)
                            if hi - lo > 24 {
                                ViewThatFits(in: .horizontal) {
                                    Text(s.part.name.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1.2).lineLimit(1)
                                        .foregroundStyle(partColor(s.part.kind).opacity(0.9))
                                    Color.clear.frame(width: 0, height: 0)
                                }
                                .frame(width: hi - lo - 8, height: 14).rotationEffect(.degrees(-90))
                                .position(x: 13, y: (lo + hi) / 2)
                            }
                        }
                        ForEach(lay.labels, id: \.time) { l in
                            Text(gutter(l.time)).font(.system(size: 10).monospacedDigit()).foregroundStyle(NotchTheme.dim)
                                .frame(width: Self.left - Self.hourX - 6, alignment: .trailing).offset(x: Self.hourX, y: l.y - 6)
                                .opacity(abs(l.y - lay.y(now)) < 12 ? 0 : 1)
                            Rectangle().fill(Color.white.opacity(0.07)).frame(width: w, height: 1).offset(x: Self.left, y: l.y)
                        }
                        ForEach(lay.segments.filter(\.collapsed), id: \.start) { s in
                            HStack(spacing: 5) {
                                Image(systemName: "moon.fill").font(.system(size: 8))
                                Text("\(Calendar.current.isDate(s.start, inSameDayAs: now) ? "" : "Tomorrow · ")Sleep · \(band(s.start))–\(band(s.end))").font(.system(size: 10))
                            }
                            .foregroundStyle(Color(white: 0.56)).padding(.leading, 8)
                            .frame(width: geo.size.width, height: DayLayout.bandHeight, alignment: .leading)
                            .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 4))
                            .offset(y: lay.y(s.start))
                        }
                        Rectangle().fill(NotchTheme.accent).frame(width: w, height: 2).offset(x: Self.left, y: lay.y(now) - 1)
                    }
                    .allowsHitTesting(false)
                    if let b = all.first(where: { $0.id == moving?.id }), let target = lay.span(b) {
                        RoundedRectangle(cornerRadius: 6).stroke(NotchTheme.accent.opacity(0.7), lineWidth: 1.5)
                            .frame(width: w, height: max(target.bottom - target.top - 1, 3))
                            .offset(x: Self.left, y: target.top)
                            .animation(.spring(duration: 0.18), value: target.top)
                            .allowsHitTesting(false)
                    }
                    ForEach(all.filter { lay.span($0) != nil }) { b in
                        let (y0, y1) = lay.span(b)!
                        let isMoving = moving?.id == b.id
                        let top = isMoving ? dragPointer.map { $0.y - $0.grab } ?? y0 : y0
                        let lane = lanes[b.id] ?? (0, 1)
                        let bw = w / Double(lane.count)
                        BlockView(block: b, now: now, height: max(y1 - y0 - 1, 3), width: bw - (lane.count > 1 ? 2 : 0),
                                  canStart: timerManager.phase == .idle, isNext: b.id == nextUp, resizing: resizing?.id == b.id) {
                            if let q = queued(b.id) { timerManager.startQueued(q) }
                        } remove: {
                            if let q = queued(b.id) { timerManager.removeFromQueue(id: q.id) }
                        } edit: {
                            edit(b)
                        } requeue: {
                            timerManager.requeue(b.id)
                        }
                        .opacity(isMoving ? 0.85 : 1)
                        .zIndex(isMoving ? 1 : 0)
                        .offset(x: Self.left + bw * Double(lane.lane), y: top)
                        .animation(isMoving ? nil : Self.settle, value: top)
                        .simultaneousGesture(TapGesture().onEnded { if editing != b.id { closeEditor() } })
                        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("day"))
                            .onChanged { v in
                                guard !dragCancelled, b.kind == .queued, queued(b.id)?.taskId != nil else { return }
                                if dragPointer == nil { dragPointer = (b.id, v.startLocation.y - y0, v.location.y) }
                                drag(to: v.location.y, lay: lay, earliest: earliest)
                            }
                            .onEnded { _ in
                                if dragCancelled { dragCancelled = false } else { endDrag(commit: true) }
                            })
                    }
                    ForEach(all.filter { ($0.kind == .queued || $0.kind == .running) && lay.span($0) != nil }) { b in
                        let y1 = lay.span(b)!.bottom
                        let lane = lanes[b.id] ?? (0, 1)
                        let bw = w / Double(lane.count)
                        ResizeHandle(width: bw - (lane.count > 1 ? 2 : 0) - DayLayout.handleClearance, cancel: { resizing = nil; resizeBase = nil }) { dy, ended in resize(b, dy: dy, ended: ended) }
                            .offset(x: Self.left + bw * Double(lane.lane), y: DayLayout.handleTop(bottom: y1 - 1))
                    }
                    Text(gutter(now)).font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.02, green: 0.08, blue: 0.05))
                        .frame(width: Self.left - Self.hourX, height: 16).background(NotchTheme.accent, in: Capsule())
                        .offset(x: Self.hourX, y: lay.y(now) - 8).allowsHitTesting(false)
                    if let d = draft {
                        editor(at: d).frame(width: w).offset(x: Self.left, y: min(lay.y(d), max(lay.height - (editing == nil ? 76 : 112), 0))).zIndex(2)
                    }
                }
                .coordinateSpace(.named("day"))
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: all.contains { $0.start < lay.windowStart && $0.end > lay.windowStart } ? 28 : 0)
                        Color.black
                    }
                }
            }
            .frame(height: lay.height) }
            .scrollPosition($scroll)
            .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, r in visible = r }
            .onAppear { scrollToNow(lay) }
            .task(id: edge) { await autoScroll(lay: lay, earliest: earliest) }
            .task(id: dragPointer?.id) { await cancelOnEscape() }
            .onChange(of: open) { _, o in if o { scrollToNow(lay) } else { closeEditor() } }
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
    let requeue: () -> Void
    @State private var hovering = false
    @Environment(\.notchExpanded) private var open

    private var minutes: Int { Int((block.end.timeIntervalSince(block.start) / 60).rounded()) }

    private var range: String { "\(clock(block.start))–\(clock(block.end))" }
    private var compact: Bool { height < 32 }
    private var tall: Bool { height >= 44 }
    private var twoRow: Bool { height >= 40 }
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
        ZStack(alignment: tall ? .topLeading : .leading) {
            shape
            inside.padding(.horizontal, 8).padding(.top, tall ? 8 : 0)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onChange(of: open) { _, o in if !o { hovering = false } }
        .onTapGesture(count: 2) {
            switch block.kind {
            case .queued: edit()
            case .notDone: requeue()
            case .done, .running: break
            }
        }
        .contextMenu {
            switch block.kind {
            case .queued: Button("Delete", role: .destructive, action: remove)
            case .notDone: Button("Requeue", action: requeue)
            case .done, .running: EmptyView()
            }
        }
        .accessibilityLabel(block.kind == .queued ? "\(block.title), drag to move, double-click to edit" : block.kind == .notDone ? "\(block.title), double-click to requeue" : block.title)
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
        case .running where !compact:
            VStack(alignment: .leading, spacing: 1) {
                MarqueeText(text: block.title, font: .system(size: 12, weight: .bold), active: hovering)
                Text("\(range) · \(left)").font(.system(size: 10, weight: .semibold)).lineLimit(1)
            }.foregroundStyle(ink).frame(maxWidth: .infinity, alignment: .leading)
        case .running:
            HStack(spacing: 4) {
                MarqueeText(text: block.title, font: .system(size: 11, weight: .bold), active: hovering)
                Text("· \(left)").font(.system(size: 10, weight: .semibold)).lineLimit(1).fixedSize()
            }.foregroundStyle(ink).frame(maxWidth: .infinity, alignment: .leading)
        case .queued where twoRow:
            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(text: block.title, font: .system(size: 11, weight: .semibold), active: hovering)
                HStack(spacing: 6) {
                    playButton
                    stamp
                    Spacer(minLength: 4)
                    grip
                }.frame(height: 22)
            }.foregroundStyle(ink)
        case .queued:
            HStack(spacing: 6) {
                MarqueeText(text: block.title, font: .system(size: 11, weight: .semibold), active: hovering)
                Spacer(minLength: 4)
                playButton
                stamp
                if !compact { grip }
            }.foregroundStyle(ink)
        case .done where twoRow, .notDone where twoRow:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if block.kind == .done { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)) }
                    MarqueeText(text: block.title, font: .system(size: 11), active: hovering)
                }
                Text("\(minutes)m").font(.system(size: 10, weight: .semibold).monospacedDigit()).lineLimit(1)
            }.foregroundStyle(ink).frame(maxWidth: .infinity, alignment: .leading)
        default:
            HStack(spacing: 5) {
                if block.kind == .done { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)) }
                MarqueeText(text: block.title, font: .system(size: 11), active: hovering)
                Spacer(minLength: 4)
                Text("\(minutes)m")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit()).lineLimit(1).fixedSize()
            }.foregroundStyle(ink)
        }
    }

    @ViewBuilder private var playButton: some View {
        if canStart && (hovering || isNext) {
            Button(action: start) {
                Image(systemName: "play.fill").font(.system(size: 8)).frame(width: 18, height: 14)
                    .foregroundStyle(Color(red: 0.02, green: 0.08, blue: 0.05))
                    .background(NotchTheme.accent, in: Capsule())
                    .frame(width: 26, height: min(22, height)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).highPriorityGesture(TapGesture().onEnded(start))
            .help("Start now").accessibilityLabel("Start \(block.title) now")
        }
    }

    private var stamp: some View {
        Text(resizing ? "\(gutter(block.start))–\(gutter(block.end)) · \(minutes)m" : compact ? "\(minutes)m" : "\(gutter(block.start)) · \(minutes)m")
            .font(.system(size: 10).monospacedDigit()).foregroundStyle(NotchTheme.dim).lineLimit(1).fixedSize()
    }

    private var grip: some View { Text("⠿").font(.system(size: 12)).foregroundStyle(Color(white: 0.45)) }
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
