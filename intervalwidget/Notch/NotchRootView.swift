// Adapted from Codenotch (MIT, (c) 2026 Vinz), github.com/vinzdg/codenotch
import SwiftUI

struct NotchRootView: View {
    let controller: NotchController
    let timer: IntervalTimerManager
    let sync: SyncClient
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
                PillReadout(timer: timer, edge: controller.edge)
                    .opacity(open ? 0 : 1)
                    .animation(NotchMotion.crossfade, value: open)
            }
            .overlay(alignment: align) { // unfolded body, fixed size and clipped by the shape while it grows
                ContentView(timerManager: timer, sync: sync, controller: controller)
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

/// What the collapsed pill shows while a task runs: a vertical bar that drains top to bottom
/// (time left, shrinking toward the bottom) with a fixed mark per check-in, and the time left under it.
private struct PillReadout: View {
    let timer: IntervalTimerManager
    let edge: NotchEdge

    /// "42m", or m:ss under 10 minutes.
    private var left: String {
        let s = timer.totalSecondsRemaining
        return s < 600 ? String(format: "%d:%02d", s / 60, s % 60) : "\((s + 59) / 60)m"
    }

    var body: some View {
        if timer.phase == .running {
            VStack(spacing: 6) {
                SegmentBar(timer: timer, vertical: true, thickness: 16, length: 170)
                Text(left)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.top, NotchLayout.flare + 8)
            .padding(.bottom, NotchLayout.flare + 18) // keep the time label clear of the bottom curve
            .padding(.horizontal, 4)
            .offset(x: (edge == .right ? -NotchLayout.flare / 2 : NotchLayout.flare / 2) + 4) // centre on the body, not the flare, then 4pt right to sit easy on the eye
        }
    }
}
