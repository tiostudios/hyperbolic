// Adapted from Codenotch (MIT, (c) 2026 Vinz), github.com/vinzdg/codenotch
import SwiftUI

struct NotchRootView: View {
    let controller: NotchController
    let timer: IntervalTimerManager
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let mode = controller.mode
        let open = mode != .pill
        let size = NotchLayout.size(mode)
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
                Group {
                    if mode == .bubble { CheckInBubble(timerManager: timer) } else { ContentView(timerManager: timer) }
                }
                .padding(.horizontal, NotchLayout.side)
                .padding(.vertical, NotchLayout.flare + 12)
                .fixedSize()
                .allowsHitTesting(open)
            }
            .clipShape(shape)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: align)
            .animation(NotchMotion.respectingReduceMotion(NotchMotion.unfold, reduce), value: mode)
            .environment(\.notchExpanded, open)
            .preferredColorScheme(.dark)
    }
}

/// What the collapsed pill shows: a progress ring and the time left while a task runs.
private struct PillReadout: View {
    let timer: IntervalTimerManager

    var body: some View {
        if timer.phase == .running {
            VStack(spacing: 5) {
                RingView(progress: timer.progress)
                Text(timer.formattedRemaining)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
                    .minimumScaleFactor(0.6)
            }
        }
    }
}
