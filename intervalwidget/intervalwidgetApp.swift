//
//  intervalwidgetApp.swift
//  intervalwidget
//
//  Created by Anh-Truc Lam on 05.04.26.
//

import SwiftUI
import CoreText
import ServiceManagement

@main
struct intervalwidgetApp: App {
    @State private var timerManager: IntervalTimerManager
    @State private var notch: NotchController
    @State private var sync: SyncClient

    init() {
        // The synchronized group copies Fonts/*.ttf into Resources; register it for this process only.
        if let url = Bundle.main.url(forResource: "Doto", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        let timer = IntervalTimerManager()
        _timerManager = State(initialValue: timer)
        let sync = SyncClient()
        sync.onPulled = { [weak timer] in timer?.syncRunning(); timer?.refreshCompleted() }
        sync.start()
        _notch = State(initialValue: NotchController(timer: timer, sync: sync))
        _sync = State(initialValue: sync)
    }

    var body: some Scene {
        MenuBarExtra {
            Button(notch.isShown ? "Hide Notch" : "Show Notch") { notch.isShown.toggle() }
            Toggle("Notch on Left Edge", isOn: Binding(
                get: { notch.edge == .left },
                set: { notch.edge = $0 ? .left : .right }
            ))
            Toggle("Launch at Login", isOn: Binding(
                get: { SMAppService.mainApp.status == .enabled },
                set: { on in
                    if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                }
            ))
            Divider()
            Button("Sync: \(sync.status)") {}.disabled(true)
            Button("Sync now") { Task { await sync.syncNow() } }
            Button("Set sync token…") { if SyncTokenPrompt.show() { Task { await sync.syncNow() } } }
            Divider()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        } label: {
            if timerManager.isRunning {
                Label(timerManager.formattedRemaining, systemImage: "timer")
            } else {
                Label("", systemImage: "timer.circle")
            }
        }
    }
}
