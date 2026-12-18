
import SwiftUI
import ServiceManagement
import Combine
import AVFoundation


struct ContentView: View {
    @Bindable var timerManager: IntervalTimerManager
    let sync: SyncClient
    let controller: NotchController
    @State private var selectedTab: Tab = .queue
    @Environment(\.notchExpanded) private var open

    enum Tab: String, CaseIterable {
        case now = "Now", queue = "Queue", today = "Today", settings = "Settings"

        var icon: String {
            switch self {
            case .now: "timer"
            case .queue: "tray.full"
            case .today: "chart.bar.xaxis"
            case .settings: "gearshape"
            }
        }
    }

    private var nowEnabled: Bool { timerManager.phase != .idle || !timerManager.queue.isEmpty }
    private var landing: Tab { timerManager.phase == .running ? .now : .queue }

    var body: some View {
        let tab = timerManager.phase == .review ? Tab.now : selectedTab == .now && !nowEnabled ? .queue : selectedTab
        VStack(spacing: 0) {
            Group {
                switch tab {
                case .now:
                    switch timerManager.phase {
                    case .idle:    NextUpView(timerManager: timerManager)
                    case .running: RunningView(timerManager: timerManager)
                    case .review:  ReviewView(timerManager: timerManager)
                    }
                case .queue: DayTimelineView(timerManager: timerManager)
                case .today: TodayView(timerManager: timerManager)
                case .settings: SettingsView(sync: sync, controller: controller)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .notchReveal(1)

            Divider().overlay(Color.white.opacity(0.08))
            TabBar(selected: $selectedTab, locked: timerManager.phase == .review, nowEnabled: nowEnabled)
                .notchReveal(0)
        }
        .frame(width: NotchLayout.contentSize.width, height: NotchLayout.contentSize.height)
        .preferredColorScheme(.dark)
        .tint(NotchTheme.accent)
        .onChange(of: timerManager.phase) { _, phase in if !(phase == .running && selectedTab == .queue) { selectedTab = landing } }
        .onChange(of: open) { _, _ in selectedTab = landing }
        .onChange(of: nowEnabled) { _, on in if !on && selectedTab == .now { selectedTab = .queue } }
    }
}


struct TabBar: View {
    @Binding var selected: ContentView.Tab
    let locked: Bool
    var nowEnabled = true

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ContentView.Tab.allCases, id: \.self) { tab in
                Button {
                    if !locked && (tab != .now || nowEnabled) { selected = tab }
                } label: {
                    Image(systemName: tab.icon).font(.system(size: 15, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(selected == tab ? NotchTheme.accent : NotchTheme.dim)
                    .background(selected == tab ? NotchTheme.accent.opacity(0.08) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.rawValue)
                .opacity(locked && selected != tab || tab == .now && !nowEnabled ? 0.35 : 1)
            }
        }
        .background(NotchTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}


extension View {
    func field(height: CGFloat = 38) -> some View {
        self.textFieldStyle(.plain)
            .font(.system(size: 14))
            .padding(.horizontal, 12).frame(height: height)
            .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(white: 0.2), lineWidth: 1))
    }
}

private func caption(_ s: String) -> some View {
    Text(s.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.8).foregroundStyle(NotchTheme.dim)
}

private struct Action: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var primary = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                HStack(spacing: 5) {
                    if let icon { Image(systemName: icon).font(.system(size: 12, weight: .bold)) }
                    Text(title).font(.system(size: 14, weight: primary ? .bold : .semibold)).lineLimit(1)
                }
                if let subtitle { Text(subtitle).font(.system(size: 10.5)).lineLimit(1).opacity(0.8) }
            }
            .frame(maxWidth: .infinity).frame(minHeight: 40)
            .padding(.horizontal, 6)
            .foregroundStyle(primary ? Color(red: 0.02, green: 0.08, blue: 0.05) : .white)
            .background(primary ? NotchTheme.accent : Color(white: 0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(primary ? .clear : Color(white: 0.2), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }
}

private struct ExtendControl: View {
    let timer: IntervalTimerManager
    var disabled = false

    var body: some View {
        HStack(spacing: 4) {
            Action(title: "−", disabled: disabled || timer.extendAmount <= IntervalTimerManager.extendMinutes) { timer.nudgeExtend(by: -5) }
                .frame(width: 26)
            Action(title: "+\(timer.extendAmount) min", disabled: disabled) { timer.extend() }
            Action(title: "+", disabled: disabled || timer.extendAmount >= 60) { timer.nudgeExtend(by: 5) }
                .frame(width: 26)
        }
    }
}

struct SegmentBar: View {
    let timer: IntervalTimerManager
    var vertical = false
    var thickness: CGFloat = 14
    var length: CGFloat? = nil
    var notch: CGFloat = 1.5

    var body: some View {
        let left = timer.barLeft, marks = timer.barMarks, fill = timer.inOvertime ? NotchTheme.warn : NotchTheme.accent
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        GeometryReader { g in
            let len = vertical ? g.size.height : g.size.width
            ZStack(alignment: vertical ? .bottom : .leading) {
                shape.fill(Color(red: 0.149, green: 0.149, blue: 0.149))
                shape.fill(fill)
                    .frame(width: vertical ? nil : len * left, height: vertical ? len * left : nil)
                    .animation(.linear(duration: 1), value: left)
                ForEach(marks, id: \.self) { m in
                    Rectangle()
                        .fill(m <= left ? Color(red: 0.05, green: 0.28, blue: 0.17) : Color(white: 0.07))
                        .frame(width: vertical ? nil : notch, height: vertical ? notch : nil)
                        .offset(x: vertical ? 0 : len * m - notch / 2, y: vertical ? -(len * m - notch / 2) : 0)
                }
            }
            .clipShape(shape)
        }
        .frame(width: vertical ? thickness : nil, height: vertical ? length : thickness)
    }
}

struct BlockReadout: View {
    let timer: IntervalTimerManager

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 6) {
            Text(timer.formattedRemaining)
                .font(.system(size: 48, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(timer.inOvertime ? NotchTheme.warn : .primary)
            Text(timer.inOvertime ? "over · \(timer.formattedBlock)" : "/ \(timer.formattedBlock)").font(.system(size: 16)).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.5)
    }
}

private struct AddedNote: View {
    let timerManager: IntervalTimerManager
    var body: some View {
        if let n = timerManager.addedNote {
            Text(n).font(.system(size: 11)).foregroundStyle(NotchTheme.accent).transition(.opacity)
        }
    }
}


struct NextUpView: View {
    @Bindable var timerManager: IntervalTimerManager

    var body: some View {
        let t = timerManager
        VStack(alignment: .leading, spacing: 12) {
            caption("Up next")
            if let next = t.nextQueued {
                Text(next.name).font(.system(size: 19, weight: .semibold)).lineLimit(3)
                Text([next.plannedStart.map(clock), "\(next.minutes)m"]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13).monospacedDigit()).foregroundStyle(NotchTheme.dim)
                Spacer(minLength: 0)
                Action(title: "Start", icon: "play.fill", primary: true) { t.startQueued(next) }
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(16)
    }
}


struct RunningView: View {
    @Bindable var timerManager: IntervalTimerManager

    var body: some View {
        let t = timerManager
        VStack(spacing: 12) {
            Text(t.taskName).font(.system(size: 19, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
            BlockReadout(timer: t)
            SegmentBar(timer: t)
            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Action(title: "Done", icon: "checkmark", primary: true) { t.finishEarly() }.frame(maxWidth: .infinity)
                ExtendControl(timer: t).frame(width: 140)
                Action(title: "Stop") { t.cancel() }.frame(width: 64)
            }
            Button { t.unstart() } label: { Label("Didn't start", systemImage: "arrow.uturn.backward") }
                .buttonStyle(.borderless).font(.system(size: 11)).foregroundStyle(NotchTheme.dim)
                .help("Back to queue · time not counted")
        }
        .padding(16)
    }
}


struct ReviewView: View {
    @Bindable var timerManager: IntervalTimerManager
    @FocusState private var noteFocused: Bool
    @FocusState private var rootFocused: Bool

    var body: some View {
        let t = timerManager
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    caption(t.timedOut ? "Time's up" : "Review")
                    if t.overtimeSeconds > 0 {
                        Text(t.formattedOvertime).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(NotchTheme.warn)
                    }
                }
                Text(t.taskName).font(.system(size: 19, weight: .semibold)).lineLimit(2)
                let ratio = t.reviewRatio
                let tint = ratio > 1.2 ? NotchTheme.warn : ratio <= 1.0 ? NotchTheme.accent : NotchTheme.dim
                Text("Planned \(t.plannedMinutes)m · Worked \(t.actualSecondsWorked / 60)m · \(Text(String(format: "%.1f×", ratio)).foregroundStyle(tint))")
                    .font(.system(size: 12)).foregroundStyle(NotchTheme.dim)
            }

            TextField("A few words on what got done", text: $timerManager.reviewComment)
                .field().focused($noteFocused)
                .onSubmit { savePrimary() }

            if let e = t.saveError { Text(e).font(.system(size: 10)).foregroundStyle(.red) }

            if t.pendingSave != nil {
                Text("Were you still working?").font(.system(size: 13, weight: .semibold))
                HStack(spacing: 8) {
                    Action(title: "Yes, count it", primary: true, disabled: t.isSaving) { t.resolveOvertime(stillWorking: true) }
                    Action(title: "No, stopped at time's up", disabled: t.isSaving) { t.resolveOvertime(stillWorking: false) }
                }
            } else if let next = t.nextQueued {
                Action(title: "Done · start next", subtitle: "\(next.name) · \(next.minutes)m", primary: true, disabled: t.isSaving) { savePrimary() }
            } else {
                Action(title: "Done", primary: true, disabled: t.isSaving) { savePrimary() }
            }

            if t.pendingSave == nil {
                HStack(spacing: 8) {
                    if t.nextQueued != nil {
                        Action(title: "Done", disabled: t.isSaving) { save(finished: true) }
                    }
                    Action(title: "Keep going", disabled: t.isSaving) { t.keepGoing() }
                    ExtendControl(timer: t, disabled: t.isSaving).frame(width: 140)
                }
                Button("Mark as not done") { save(finished: false) }
                    .buttonStyle(.borderless).font(.system(size: 11)).foregroundStyle(NotchTheme.dim)
                    .disabled(t.isSaving)
                Button { t.unstart() } label: { Label("Didn't start", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(.borderless).font(.system(size: 11)).foregroundStyle(NotchTheme.dim)
                    .help("Back to queue · time not counted")
                    .disabled(t.isSaving)
            }
            if t.pendingSave == nil, !t.nextChoices.isEmpty {
                caption("Pick the next one")
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(t.nextChoices) { c in
                            Button { save(finished: true, next: c.pick) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: c.stopped ? "arrow.counterclockwise" : "play.fill").font(.system(size: 10)).frame(width: 14)
                                    Text(c.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(c.stopped ? "stopped · \(c.minutes)m" : "\(c.minutes)m").font(.system(size: 10.5)).foregroundStyle(NotchTheme.dim)
                                }
                                .padding(.horizontal, 10).frame(height: 30)
                                .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain).disabled(t.isSaving)
                        }
                    }
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .focusable().focusEffectDisabled().focused($rootFocused)
        .onAppear { rootFocused = true }
        .onKeyPress(phases: .down) { press in
            guard !noteFocused, t.pendingSave == nil else { return .ignored }
            switch press.characters.lowercased() {
            case "\r": savePrimary()
            case "d": save(finished: true)
            case "n": save(finished: false)
            case "u": if !t.isSaving { t.unstart() }
            case "k": if !t.isSaving { t.keepGoing() }
            case "+": t.extend()
            default: return .ignored
            }
            return .handled
        }
    }

    private func savePrimary() { save(finished: true, next: timerManager.nextQueued.map(NextPick.queued) ?? .none) }

    private func save(finished: Bool, next: NextPick = .none) {
        if !timerManager.isSaving { timerManager.submitReview(finished: finished, next: next) }
    }
}


struct TodayView: View {
    @Bindable var timerManager: IntervalTimerManager
    @State private var backlogDraft = ""

    var body: some View {
        let t = timerManager
        let over = t.overEstimate
        VStack(alignment: .leading, spacing: 10) {
            caption("Today")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                Tile(value: "\(t.doneCount)", label: "Done", color: NotchTheme.accent)
                Tile(value: "\(t.focusedSeconds / 60)m", label: "Focused", color: .white)
                Tile(value: over.map { String(format: "%.1f×", $0) } ?? "–", label: "Over estimate",
                     color: (over ?? 0) > 1 ? NotchTheme.warn : .white)
                Tile(value: "\(t.notDoneCount)", label: "Not done", color: .white)
            }
            caption("Backlog").padding(.top, 6)
            TextField("Add to backlog", text: $backlogDraft).field(height: 46)
                .onSubmit { t.addToBacklog(name: backlogDraft); backlogDraft = "" }
            AddedNote(timerManager: t)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(t.backlog) { item in
                        HStack(spacing: 8) {
                            Text(item.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                            Spacer(minLength: 0)
                            Button("→ plan") { t.planBacklog(item) }
                                .buttonStyle(.borderless).font(.system(size: 12, weight: .semibold)).foregroundStyle(NotchTheme.accent)
                                .help("Move to today's queue")
                            Button { t.removeFromBacklog(item) } label: { Image(systemName: "trash").font(.system(size: 11)) }
                                .buttonStyle(.borderless).foregroundStyle(NotchTheme.dim).help("Delete")
                        }
                        .padding(.horizontal, 14).frame(height: 46)
                        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .padding(16)
        .onAppear { t.refreshCompleted() }
    }

    private struct Tile: View {
        let value: String, label: String, color: Color
        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.system(size: 28, weight: .bold)).foregroundStyle(color).minimumScaleFactor(0.6).lineLimit(1)
                Text(label).font(.system(size: 12)).foregroundStyle(NotchTheme.dim)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 14))
        }
    }
}


struct SettingsView: View {
    let sync: SyncClient
    @Bindable var controller: NotchController
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var muted = SoundPrefs.systemMuted
    @AppStorage("sound.volume") private var volume = 1.0
    @AppStorage("voice.enabled") private var voiceOn = true
    @AppStorage("voice.id") private var voiceId = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            caption("Settings")
            Text("Sync: \(sync.line)").font(.system(size: 12)).foregroundStyle(NotchTheme.dim).lineLimit(2)
            HStack(spacing: 8) {
                Action(title: "Sync now") { Task { await sync.syncNow() } }
                Action(title: "Set sync token") { if SyncTokenPrompt.show() { Task { await sync.syncNow() } } }
            }
            Toggle("Launch at login", isOn: Binding(
                get: { launchAtLogin },
                set: { on in
                    if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }
            ))
            Toggle("Notch on left edge", isOn: Binding(
                get: { controller.edge == .left },
                set: { controller.edge = $0 ? .left : .right }
            ))
            HStack {
                Text("Show on").font(.system(size: 12))
                Spacer(minLength: 0)
                Picker("", selection: $controller.screenPref) {
                    Text("This Mac's screen").tag(ScreenChoice.builtin)
                    Text("Follow the mouse").tag(ScreenChoice.follow)
                    Text("Main display").tag(ScreenChoice.main)
                    ForEach(NSScreen.screens, id: \.self) { s in
                        if let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber { Text(s.localizedName).tag(id.stringValue) }
                    }
                }.labelsHidden().frame(width: 150)
            }
            soundsSection
            Spacer(minLength: 0)
            Action(title: "Quit") { NSApplication.shared.terminate(nil) }
        }
        .toggleStyle(.checkbox).font(.system(size: 13))
        .padding(16)
    }

    @ViewBuilder private var soundsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            caption("Sounds")
            soundRow("Start", "start", "Hero")
            soundRow("Check-in", "checkin", "Ping")
            soundRow("Time's up", "timeup", "Sosumi")
            HStack(spacing: 6) {
                Toggle("Voice announcements", isOn: $voiceOn).font(.system(size: 12))
                Spacer(minLength: 0)
                Picker("", selection: $voiceId) {
                    Text("System default").tag("")
                    ForEach(Voice.choices, id: \.identifier) { Text(Voice.label($0)).tag($0.identifier) }
                }.labelsHidden().frame(width: 120).disabled(!voiceOn)
                Button { Voice.say("25 minutes left", force: true) } label: { Image(systemName: "play.fill").font(.system(size: 10)) }
                    .buttonStyle(.borderless).help("Preview voice")
            }
            HStack(spacing: 8) {
                Image(systemName: "speaker.wave.2").font(.system(size: 11)).foregroundStyle(NotchTheme.dim)
                Slider(value: $volume, in: 0...1)
                Text("\(Int(volume * 100))%").font(.system(size: 11)).foregroundStyle(NotchTheme.dim).frame(width: 34, alignment: .trailing)
            }
            Text("Relative to your Mac's output volume").font(.system(size: 11)).foregroundStyle(NotchTheme.dim)
            if muted { Text("Mac sound is muted").font(.system(size: 11)).foregroundStyle(.orange) }
        }
        .onAppear { muted = SoundPrefs.systemMuted }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in muted = SoundPrefs.systemMuted }
    }

    private func soundRow(_ title: String, _ kind: String, _ fallback: String) -> some View {
        let sel = Binding(get: { SoundPrefs.name(kind, fallback) }, set: { UserDefaults.standard.set($0, forKey: "sound.\(kind)") })
        return HStack(spacing: 6) {
            Text(title).font(.system(size: 12))
            Spacer(minLength: 0)
            SoundPicker(selection: sel)
            Button { SoundPrefs.play(sel.wrappedValue) } label: { Image(systemName: "play.fill").font(.system(size: 10)) }
                .buttonStyle(.borderless).help("Preview")
        }
    }
}

private struct SoundPicker: View {
    @Binding var selection: String
    @State private var current = ""
    var body: some View {
        Picker("", selection: $current) { ForEach(SoundPrefs.available, id: \.self) { Text($0).tag($0) } }
            .labelsHidden().frame(width: 120)
            .onAppear { current = selection }
            .onChange(of: current) { _, v in selection = v }
    }
}
