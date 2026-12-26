import SwiftUI
import AVFoundation
import RockyCore

/// Live camera preview (mirrored for the user) used ONLY in Setup and Practice Mode (spec §3).
/// Optionally overlays the hand-position guide and/or developer debug joints & feature readouts.
struct CameraPreviewView: View {
    @ObservedObject var appState: AppState
    var showHandGuide: Bool = false
    var showDebugOverlay: Bool = false

    var body: some View {
        ZStack {
            CaptureLayerView(session: appState.camera.session, fill: !showDebugOverlay)
                .background(Color.black)

            if showHandGuide {
                handGuideOverlay
            }

            if showDebugOverlay {
                HandJointDebugOverlay(
                    hand: appState.latestHand,
                    features: appState.latestFeatures,
                    state: appState.classifierState,
                    reason: appState.classifierReason,
                    quality: appState.latestQuality,
                    brightness: appState.latestBrightness,
                    thresholds: appState.settingsStore.settings.thresholds,
                    pinchDebug: appState.pinchDebug,
                    seekSeconds: appState.settingsStore.settings.seekSeconds
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(guideBorderColor, lineWidth: showHandGuide ? 2.5 : 1)
        )
    }

    private var guideBorderColor: Color {
        guard showHandGuide else { return Color.primary.opacity(0.15) }
        return appState.latestQuality == .ok ? .green : .orange.opacity(0.6)
    }

    private var handGuideOverlay: some View {
        ZStack {
            // Dashed framing guide showing where to hold the hand
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    appState.latestQuality == .ok ? Color.green : Color.white.opacity(0.75),
                    style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                )
                .padding(32)
            if appState.latestHand == nil {
                VectorHandView(pose: .open, filled: false, accent: .white.opacity(0.6), size: 92)
            }
        }
        .allowsHitTesting(false)
    }
}

/// NSViewRepresentable hosting an AVCaptureVideoPreviewLayer (mirrored horizontally for natural user feedback).
struct CaptureLayerView: NSViewRepresentable {
    let session: AVCaptureSession
    var fill: Bool = true

    func makeNSView(context: Context) -> PreviewHostView {
        let v = PreviewHostView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        return v
    }

    func updateNSView(_ nsView: PreviewHostView, context: Context) {
        if nsView.previewLayer.session !== session {
            nsView.previewLayer.session = session
        }
        nsView.previewLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        if let conn = nsView.previewLayer.connection, conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = true
        }
    }

    final class PreviewHostView: NSView {
        let previewLayer = AVCaptureVideoPreviewLayer()
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = previewLayer
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            previewLayer.frame = bounds
            if let conn = previewLayer.connection, conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = true
            }
        }
    }
}

/// Developer debug overlay (spec §3 Practice mode & Milestone 2):
/// draws all 21 hand joints, bone connections, and live classifier state + threshold readouts.
struct HandJointDebugOverlay: View {
    let hand: HandFrame?
    let features: PoseFeatures?
    let state: ClassifierState
    let reason: String
    let quality: TrackingQuality
    let brightness: Double
    let thresholds: GestureThresholds
    let pinchDebug: PinchDebugInfo
    let seekSeconds: Int

    private static let bones: [(JointName, JointName)] = [
        (.wrist, .thumbCMC), (.thumbCMC, .thumbMP), (.thumbMP, .thumbIP), (.thumbIP, .thumbTip),
        (.wrist, .indexMCP), (.indexMCP, .indexPIP), (.indexPIP, .indexDIP), (.indexDIP, .indexTip),
        (.wrist, .middleMCP), (.middleMCP, .middlePIP), (.middlePIP, .middleDIP), (.middleDIP, .middleTip),
        (.wrist, .ringMCP), (.ringMCP, .ringPIP), (.ringPIP, .ringDIP), (.ringDIP, .ringTip),
        (.wrist, .littleMCP), (.littleMCP, .littlePIP), (.littlePIP, .littleDIP), (.littleDIP, .littleTip),
        (.indexMCP, .middleMCP), (.middleMCP, .ringMCP), (.ringMCP, .littleMCP),
    ]

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Skeleton & joint dots
            if let hand {
                Canvas { ctx, sz in
                    func pt(_ v: Vec2) -> CGPoint {
                        CGPoint(x: v.x * sz.width, y: (1 - v.y) * sz.height)
                    }
                    for (a, b) in Self.bones {
                        guard let pa = hand[a], let pb = hand[b] else { continue }
                        var p = Path()
                        p.move(to: pt(pa))
                        p.addLine(to: pt(pb))
                        ctx.stroke(p, with: .color(.cyan.opacity(0.85)), lineWidth: 2)
                    }
                    for (name, v) in hand.joints {
                        let p = pt(v)
                        let isTip = name == .thumbTip || name == .indexTip || name == .middleTip || name == .ringTip || name == .littleTip
                        let r: CGFloat = isTip ? 5 : 3.5
                        let circle = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                        ctx.fill(circle, with: .color(isTip ? .yellow : .green))
                    }
                }
            }

            // Live classifier & threshold HUD (top-left)
            VStack(alignment: .leading, spacing: 3) {
                Text("STATE: \(state.rawValue) (\(quality.rawValue))")
                Text("REASON: \(reason)")
                if let f = features {
                    Text(String(format: "POSE: %@  conf=%.2f  scale=%.3f  luma=%.2f",
                                f.pose.rawValue, f.confidence, f.scale, brightness))
                    Text(String(format: "FINGERS: I=%.2f(%@) M=%.2f(%@) R=%.2f(%@) L=%.2f(%@)",
                                f.fingerRatios[0], short(f.fingerStates[0]),
                                f.fingerRatios[1], short(f.fingerStates[1]),
                                f.fingerRatios[2], short(f.fingerStates[2]),
                                f.fingerRatios[3], short(f.fingerStates[3])))
                    Text(String(format: "PINCH STATE: %@   DIST: %.2f (enter<%.2f rel>%.2f)",
                                pinchDebug.state.rawValue, f.pinchDistance, thresholds.pinchEngage, thresholds.pinchRelease))
                    Text(String(format: "ANCHOR dX/dY (scale): dx=%+.2f  dy=%+.2f   RATIO: %.2f (need>=%.2f)",
                                pinchDebug.anchorDxNorm, pinchDebug.anchorDyNorm, pinchDebug.axisDominanceRatio, thresholds.pinchAxisDominanceRatio))
                    Text("AXIS LOCK: \(pinchDebug.axisDecision)")
                    let lastSeekStr = pinchDebug.lastSeekDirection.map { $0 == .right ? "+\(seekSeconds)s R" : "-\(seekSeconds)s L" } ?? "none"
                    Text(String(format: "SEEK ACCUM: %+.2f / %.2f  SEEK EV: %d (%@)  VOL EV: %d",
                                pinchDebug.seekAccumulatorNorm, thresholds.pinchSeekStepScale,
                                pinchDebug.seekStepsEmitted, lastSeekStr, pinchDebug.volumeEventsEmitted))
                } else {
                    Text(String(format: "NO HAND  luma=%.2f", brightness))
                }
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.white)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.68)))
            .padding(8)
        }
        .allowsHitTesting(false)
    }

    private func short(_ s: FingerState) -> String {
        switch s { case .extended: return "E"; case .between: return "-"; case .curled: return "C" }
    }
}
