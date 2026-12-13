//
//  intervalwidgetApp.swift
//  intervalwidget
//
//  Created by Anh-Truc Lam on 05.04.26.
//

import SwiftUI

@main
struct intervalwidgetApp: App {
    @State private var timerManager = IntervalTimerManager()

    var body: some Scene {
        MenuBarExtra {
            ContentView(timerManager: timerManager)
        } label: {
            if timerManager.isRunning {
                Label(timerManager.formattedCountdown, systemImage: "timer")
            } else {
                Label("", systemImage: "timer.circle")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
