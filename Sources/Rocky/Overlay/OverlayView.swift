import SwiftUI
import RockyCore

/// Live floating HUD view (spec §5.3).
/// Compact, legible in light & dark mode, never relies on colour alone, respects Reduce Motion and intensity.
struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    @State private var pulse = false
    @State private var wobble = false

    private var reduced: Bool { model.effectiveIntensity != .full }
    private var minimal: Bool { model.effectiveIntensity == .minimal }
    private var scale: CGFloat { CGFloat(model.size.scale) }

    var body: some View {
        ZStack {
            if model.mode != .hidden {
                pillContent
                    .scaleEffect(scale)
                    .transition(reduced ? .opacity : .asymmetric(
                        insertion: .scale(scale: 0.90).combined(with: .opacity),
                        removal: .scale(scale: 0.92).combined(with: .opacity)
                    ))
                    .animation(minimal ? nil : .easeOut(duration: 0.24), value: model.mode)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if !reduced {
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
        }
    }

    @ViewBuilder
    private var pillContent: some View {
        // Scroll uses a deliberately compact edge pill so it never covers content being scrolled (spec §4.6).
        if case .scroll(let dir) = model.mode {
            HStack(spacing: 8) {
                VStack(spacing: 2) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(dir > 0 ? Color.indigo : Color.secondary.opacity(0.4))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(dir < 0 ? Color.indigo : Color.secondary.opacity(0.4))
                }
                if model.showLabels {
                    Text(dir > 0 ? "Scrolling up" : (dir < 0 ? "Scrolling down" : "Scroll ready"))
                        .font(.system(size: 12, weight: .semibold))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(hudBackground)
        } else {
            HStack(spacing: 12) {
                leadingVisual
                if model.showLabels {
                    labelStack
                }
                if let rem = model.autoOffRemaining {
                    autoOffRing(remaining: rem, total: model.autoOffTotal)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(hudBackground)
            .offset(x: wobble && !reduced ? -4 : 0)
            .onChange(of: model.mode) { _, newMode in
                if case .notSure = newMode, !reduced {
                    withAnimation(.easeInOut(duration: 0.08).repeatCount(3, autoreverses: true)) {
                        wobble = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { wobble = false }
                }
            }
        }
    }

    private var hudBackground: some View {
        Capsule(style: .continuous)
            .fill(.regularMaterial)
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Color.primary.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
    }

    @ViewBuilder
    private var leadingVisual: some View {
        switch model.mode {
        case .hidden:
            EmptyView()
        case .activating:
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.green)
        case .searching:
            Image(systemName: "hand.raised")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.secondary)
                .opacity(reduced ? 0.85 : (pulse ? 1.0 : 0.45))
        case .handTracked(let pose):
            ZStack {
                Circle()
                    .stroke(Color.green.opacity(0.55), lineWidth: 2)
                    .frame(width: 34, height: 34)
                VectorHandView(pose: pose, filled: true, accent: .green, size: 26)
            }
        case .holdProgress(let dir, let prog):
            ZStack {
                Circle().stroke(Color.primary.opacity(0.15), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: CGFloat(max(0.02, min(1, prog))))
                    .stroke(Color.teal, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: dir == .right ? "forward.end.fill" : "backward.end.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.teal)
            }
            .frame(width: 34, height: 34)
        case .feedback(let icon, _, let accent, let pose):
            HStack(spacing: 6) {
                if let pose {
                    VectorHandView(pose: pose, filled: true, accent: accent.color, size: 28)
                }
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(accent.color)
            }
        case .pinchGrab:
            HStack(spacing: 8) {
                VectorHandView(pose: .pinch, filled: true, accent: .accentColor, size: 28)
                VStack(spacing: 2) {
                    Image(systemName: "arrow.up.and.down").font(.system(size: 11, weight: .bold)).foregroundStyle(.blue)
                    Image(systemName: "arrow.left.and.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.purple)
                }
            }
        case .pinchSeek(let total, let dir):
            HStack(spacing: 8) {
                // Dimmed vertical axis hint + highlighted horizontal seek chevrons
                Image(systemName: "arrow.up.and.down")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary.opacity(0.32))
                Image(systemName: dir == .left ? "backward.fill" : (dir == .right ? "forward.fill" : "arrow.left.and.right"))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.purple)
                // Mini timeline bar
                ZStack(alignment: .center) {
                    Capsule().fill(Color.primary.opacity(0.14)).frame(width: 64, height: 6)
                    Capsule()
                        .fill(Color.purple)
                        .frame(width: min(32, max(8, CGFloat(abs(total)) * 0.9)), height: 6)
                        .offset(x: total == 0 ? 0 : (total > 0 ? 12 : -12))
                }
            }
        case .volume(let level):
            HStack(spacing: 8) {
                // Dimmed horizontal seek hint + highlighted vertical volume bar
                Image(systemName: "arrow.left.and.right")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary.opacity(0.32))
                Image(systemName: level <= 0.01 ? "speaker.slash.fill" : (level < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.blue)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.16)).frame(width: 84, height: 8)
                    Capsule().fill(Color.blue).frame(width: max(8, 84 * CGFloat(level)), height: 8)
                }
            }
        case .scroll:
            EmptyView()
        case .notSure:
            Image(systemName: "questionmark.circle.fill")
                .font(.system(size: 22))
                .foregroundStyle(.yellow)
        case .tooDark:
            Image(systemName: "moon.fill")
                .font(.system(size: 20))
                .foregroundStyle(.orange)
        case .handLost:
            Image(systemName: "eye.slash")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
        case .permissionProblem:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.red)
        case .deactivating:
            Image(systemName: "hand.raised.slash")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var labelStack: some View {
        switch model.mode {
        case .hidden:
            EmptyView()
        case .activating:
            VStack(alignment: .leading, spacing: 1) {
                Text("Gesture mode on").font(.system(size: 13, weight: .semibold))
                Text("Show your hand").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        case .searching(let showHint):
            VStack(alignment: .leading, spacing: 1) {
                Text("Show your hand").font(.system(size: 13, weight: .semibold))
                if showHint {
                    Text("Hold your hand up, facing the camera").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        case .handTracked(let pose):
            VStack(alignment: .leading, spacing: 1) {
                Text("Listening").font(.system(size: 13, weight: .semibold))
                Text(pose.label).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        case .holdProgress(let dir, _):
            VStack(alignment: .leading, spacing: 1) {
                Text(dir == .right ? "Next track…" : "Previous track…").font(.system(size: 13, weight: .semibold))
                Text("Hold still").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        case .feedback(_, let label, _, _):
            Text(label).font(.system(size: 14, weight: .semibold))
        case .pinchGrab:
            VStack(alignment: .leading, spacing: 1) {
                Text("Grabbed").font(.system(size: 13, weight: .semibold))
                Text("Up/down: volume · Left/right: seek").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        case .pinchSeek(let total, _):
            VStack(alignment: .leading, spacing: 1) {
                Text(total == 0 ? "Seek ready" : (total > 0 ? "+\(total)s" : "\(total)s"))
                    .font(.system(size: 14, weight: .bold).monospacedDigit())
                    .foregroundStyle(.purple)
                Text("Horizontal locked").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        case .volume(let level):
            Text("\(Int(round(level * 100)))%")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
        case .scroll:
            EmptyView()
        case .notSure(let msg):
            Text(msg).font(.system(size: 12, weight: .medium))
        case .tooDark:
            Text("Too dark to see your hand").font(.system(size: 12, weight: .medium))
        case .handLost:
            Text("Hand lost").font(.system(size: 12, weight: .medium))
        case .permissionProblem(let msg):
            Text(msg).font(.system(size: 12, weight: .semibold)).foregroundStyle(.red)
        case .deactivating:
            Text("Gesture mode off").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    private func autoOffRing(remaining: Double, total: Double) -> some View {
        let frac = max(0, min(1, remaining / max(0.1, total)))
        return ZStack {
            Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: CGFloat(frac))
                .stroke(Color.orange, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(max(1, Int(ceil(remaining))))")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.orange)
        }
        .frame(width: 24, height: 24)
        .accessibilityLabel("Turning off in \(max(1, Int(ceil(remaining)))) seconds")
    }
}
