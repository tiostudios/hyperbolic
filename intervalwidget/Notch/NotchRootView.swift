// Adapted from Codenotch (MIT, (c) 2026 Vinz), github.com/vinzdg/codenotch
import SwiftUI

struct NotchRootView: View {
    let controller: NotchController
    let timer: IntervalTimerManager
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let open = controller.isExpanded
        let size = open ? NotchLayout.expanded : NotchLayout.pill(for: timer.phase)
        let shape = SideNotchShape(edge: controller.edge)
        let align: Alignment = controller.edge == .right ? .topTrailing : .topLeading // pill pinned near the top, unfolds downward

        Color.clear
            .frame(width: size.width, height: size.height)
            .background(shape.fill(Color.black))
            .overlay { // collapsed readout, centred in the pill
                PillReadout(timer: timer)
                    .opacity(open ? 0 : 1)
                    .animation(NotchMotion.crossfade, value: open)
            }
            .overlay(alignment: align) { // unfolded body, fixed size and clipped by the shape while it grows
                ContentView(timerManager: timer)
                    .padding(.horizontal, NotchLayout.side)
                    .padding(.vertical, NotchLayout.flare + 12)
                    .fixedSize()
                    .allowsHitTesting(open)
            }
            .clipShape(shape)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: align)
            .animation(NotchMotion.respectingReduceMotion(NotchMotion.unfold, reduce), value: open)
            .animation(NotchMotion.respectingReduceMotion(NotchMotion.unfold, reduce), value: timer.phase)
            .environment(\.notchExpanded, open)
            .preferredColorScheme(.dark)
    }
}

/// What the collapsed pill shows: a progress ring and the time left while a timer runs.
private struct PillReadout: View {
    let timer: IntervalTimerManager

    var body: some View {
        switch timer.phase {
        case .idle:
            EmptyView()
        case .running:
            VStack(spacing: 5) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.14), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: max(0.001, timer.intervalProgress))
                        .stroke(NotchTheme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 1), value: timer.intervalProgress)
                }
                .frame(width: 24, height: 24)
                Text(timer.formattedCountdown)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
                    .minimumScaleFactor(0.7)
            }
        case .review:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 22))
                .foregroundStyle(NotchTheme.accent)
        }
    }
}
