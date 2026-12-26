import SwiftUI
import Combine
import RockyCore

/// Guided, animated personal gesture enrollment flow (Phase 1).
/// Teaches and captures at the same time, quality-gates every sample with specific feedback,
/// respects Reduce Motion, and stores hand landmarks locally only (never images or video).
struct EnrollmentView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var enrollmentStore: EnrollmentStore
    var onComplete: (_ enrolled: Bool) -> Void

    private static let enrollmentOrder: [GestureLabel] = [
        .play, .pause, .volume, .swipeLeft, .swipeRight, .pointLeft, .pointRight, .scroll, .none
    ]
    private static let targetSamplesPerClass = 24

    @State private var stepIndex: Int = 0
    @State private var samples: [EnrollmentSample] = []
    @State private var isCapturing: Bool = false
    @State private var lastCaptureTime: Date = .distantPast
    @State private var statusMessage: String = "Press Start Capturing when you're ready."
    @State private var statusIsError: Bool = false
    @State private var recentFrames: [RecordedFrame] = []
    @State private var capturePulse: Bool = false

    private var currentLabel: GestureLabel {
        Self.enrollmentOrder[min(stepIndex, Self.enrollmentOrder.count - 1)]
    }

    private var samplesForCurrent: Int {
        samples.filter { $0.label == currentLabel }.count
    }

    private var currentVariation: EnrollmentVariation {
        if currentLabel == .none { return .natural }
        let variations: [EnrollmentVariation] = [.normal, .closer, .farther, .tiltLeft, .tiltRight]
        let bucket = min(variations.count - 1, (samplesForCurrent * variations.count) / max(1, Self.targetSamplesPerClass))
        return variations[bucket]
    }

    private var reducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || settingsStore.settings.animationIntensity != .full
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(spacing: 16) {
                    Text("Rocky learns your hand gestures on your Mac.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Text("\(stepIndex + 1) of \(Self.enrollmentOrder.count): \(currentLabel.displayName)")
                        .font(.title2.bold())

                    // Guided animation + live camera preview side by side
                    HStack(spacing: 14) {
                        VStack(spacing: 6) {
                            Text("Guide").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            guideAnimation
                        }
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 6) {
                            Text("Live Camera (Never Recorded)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            CameraPreviewView(
                                appState: appState,
                                showHandGuide: true,
                                showDebugOverlay: settingsStore.settings.developerDebug
                            )
                            .frame(height: 150)
                        }
                        .frame(maxWidth: .infinity)
                    }

                    // Variation prompt + Progress ring
                    HStack(spacing: 18) {
                        progressRing

                        VStack(alignment: .leading, spacing: 5) {
                            Text("Variation: \(currentVariation.rawValue)")
                                .font(.headline)
                            Text(variationHint)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                Image(systemName: statusIsError ? "exclamationmark.triangle.fill" : (samplesForCurrent >= Self.targetSamplesPerClass ? "checkmark.circle.fill" : "hand.raised.fill"))
                                    .foregroundStyle(statusIsError ? .orange : (samplesForCurrent >= Self.targetSamplesPerClass ? .green : Color.accentColor))
                                Text(statusMessage)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(statusIsError ? .orange : .primary)
                            }
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 12).fill(statusIsError ? Color.orange.opacity(0.08) : Color.primary.opacity(0.04)))

                    // Capture controls
                    HStack(spacing: 12) {
                        Button(isCapturing ? "Pause Capturing" : (samplesForCurrent >= Self.targetSamplesPerClass ? "Capture More" : "Start Capturing")) {
                            isCapturing.toggle()
                            if isCapturing {
                                statusMessage = currentLabel == .none
                                    ? "Move naturally — typing, resting, reaching, talking…"
                                    : "Show your \(currentLabel.shortName) gesture now…"
                                statusIsError = false
                            } else {
                                statusMessage = "Paused."
                                statusIsError = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isCapturing ? .orange : .accentColor)

                        if samplesForCurrent > 0 {
                            Button("Clear This Gesture") {
                                samples.removeAll { $0.label == currentLabel }
                                statusMessage = "Cleared samples for \(currentLabel.shortName)."
                                statusIsError = false
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    Text("Only hand-landmark coordinates are stored locally in Application Support. No camera images or video are ever saved.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(22)
            }
            Divider()
            footer
        }
        .frame(width: 660, height: 590)
        .onAppear {
            appState.setEnrollmentActive(true)
        }
        .onDisappear {
            isCapturing = false
            appState.setEnrollmentActive(false)
        }
        .onReceive(appState.trackerOutputSubject) { output in
            handleFrame(output)
        }
    }

    private var header: some View {
        HStack {
            Image(systemName: "hand.raised.fingers.spread.fill")
                .foregroundStyle(Color.accentColor)
            Text("Personal Gesture Calibration")
                .font(.headline)
            Spacer()
            Button("Skip & Use Standard Mode") {
                isCapturing = false
                onComplete(false)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var guideAnimation: some View {
        if let lesson = lessonFor(currentLabel) {
            GestureLessonAnimationView(lesson: lesson, reducedMotion: reducedMotion)
        } else {
            // Animated natural-movement guide for the "none" class
            VStack(spacing: 10) {
                Image(systemName: "hands.sparkles")
                    .font(.system(size: 38))
                    .foregroundStyle(.secondary)
                    .scaleEffect(capturePulse && !reducedMotion ? 1.06 : 1.0)
                Text("Move naturally — don't make a gesture")
                    .font(.callout.weight(.semibold))
                Text("Resting hand, typing, talking, reaching, or half-formed poses.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .frame(height: 150)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color.primary.opacity(0.05)))
        }
    }

    private var progressRing: some View {
        let prog = min(1.0, Double(samplesForCurrent) / Double(Self.targetSamplesPerClass))
        return ZStack {
            Circle().stroke(Color.primary.opacity(0.14), lineWidth: 6)
            Circle()
                .trim(from: 0, to: CGFloat(prog))
                .stroke(prog >= 1 ? Color.green : Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reducedMotion ? nil : .easeOut(duration: 0.2), value: prog)
            VStack(spacing: 0) {
                Text("\(samplesForCurrent)")
                    .font(.headline.monospacedDigit())
                Text("of \(Self.targetSamplesPerClass)")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 66, height: 66)
        .accessibilityLabel("\(samplesForCurrent) of \(Self.targetSamplesPerClass) samples captured")
    }

    private var footer: some View {
        HStack {
            if stepIndex > 0 {
                Button("Back") {
                    isCapturing = false
                    stepIndex -= 1
                    recentFrames = []
                }
            }
            Spacer()
            if samplesForCurrent < Self.targetSamplesPerClass {
                Button("Skip this gesture") {
                    advanceOrFinish()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.trailing, 8)
            }
            Button(stepIndex == Self.enrollmentOrder.count - 1 ? "Save Personal Profile" : "Next Gesture") {
                advanceOrFinish()
            }
            .buttonStyle(.borderedProminent)
            .disabled(stepIndex < Self.enrollmentOrder.count - 1 ? samplesForCurrent < 6 : false)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var variationHint: String {
        if currentLabel == .none {
            return "Helps Rocky learn what normal hand movement looks like so it avoids false triggers."
        }
        switch currentLabel {
        case .play: return "Hold a closed fist briefly, then open your hand smoothly."
        case .pause: return "Hold an open hand briefly, then close all four fingers into a fist."
        case .volume: return "Pinch thumb and index finger together and move up and down."
        case .swipeLeft: return "Pinch thumb and index finger together, then move your pinched hand left."
        case .swipeRight: return "Pinch thumb and index finger together, then move your pinched hand right."
        case .pointLeft: return "Extend your index finger pointing to your left and hold still."
        case .pointRight: return "Extend your index finger pointing to your right and hold still."
        case .scroll: return "Hold index and middle fingers up together and move up and down."
        case .none: return ""
        }
    }

    private func lessonFor(_ label: GestureLabel) -> GestureLesson? {
        switch label {
        case .play: return .play
        case .pause: return .pause
        case .volume: return .volume
        case .swipeLeft, .swipeRight: return .seek
        case .pointLeft, .pointRight: return .trackSkip
        case .scroll: return .scroll
        case .none: return nil
        }
    }

    private func poseClassFor(_ label: GestureLabel) -> HandPose {
        switch label {
        case .play: return .open
        case .pause: return .fist
        case .volume: return .pinch
        case .swipeLeft, .swipeRight: return .pinch
        case .pointLeft: return .pointLeft
        case .pointRight: return .pointRight
        case .scroll: return .twoFinger
        case .none: return .unknown
        }
    }

    private func handleFrame(_ output: TrackerOutput) {
        guard isCapturing else { return }

        // Keep a short rolling buffer (~0.7s @ 30fps) so each accepted sample stores its landmark sequence for Phase 2.
        let rf = RecordedFrame(
            timestamp: output.timestamp,
            joints: output.hand?.joints ?? [:],
            jointConfidences: output.hand?.jointConfidences ?? [:],
            overallConfidence: output.hand?.confidence ?? 0,
            handScale: output.hand?.scale ?? 0,
            chirality: output.hand?.chirality ?? .unknown,
            brightness: output.brightness,
            classifierState: appState.classifierState,
            emittedEvents: []
        )
        recentFrames.append(rf)
        if recentFrames.count > 22 { recentFrames.removeFirst(recentFrames.count - 22) }

        // Pace captures (~2.5 samples/second) so adjacent identical frames aren't duplicated
        let minGap: TimeInterval = (currentLabel == .none) ? 0.35 : 0.45
        guard Date().timeIntervalSince(lastCaptureTime) >= minGap else { return }

        let thresholds = settingsStore.settings.thresholds
        let gate = EnrollmentQualityGate.validate(
            hand: output.hand,
            brightness: output.brightness,
            thresholds: thresholds
        )
        switch gate {
        case .rejected(let reason):
            statusMessage = reason
            statusIsError = true
            return
        case .accepted:
            break
        }

        guard let hand = output.hand, let vec = LandmarkNormalizer.poseFeatureVector(from: hand) else { return }

        // For horizontal pinch-seek, require visible horizontal motion while pinched before accepting
        if currentLabel == .swipeLeft || currentLabel == .swipeRight {
            if let firstHand = recentFrames.first(where: { !$0.joints.isEmpty })?.asHandFrame() {
                let dxNorm = (hand.center.x - firstHand.center.x) / max(hand.scale, 0.05)
                let expectedSign: Double = (currentLabel == .swipeRight) ? 1.0 : -1.0
                if dxNorm * expectedSign < thresholds.pinchDeadZoneScale {
                    statusMessage = "Pinch and move your hand clearly to your \(currentLabel == .swipeRight ? "right" : "left")."
                    statusIsError = true
                    return
                }
            }
        }

        lastCaptureTime = Date()
        let sample = EnrollmentSample(
            label: currentLabel,
            poseClass: poseClassFor(currentLabel),
            variation: currentVariation,
            featureVector: vec,
            frames: recentFrames
        )
        samples.append(sample)
        capturePulse.toggle()
        statusIsError = false

        if samplesForCurrent >= Self.targetSamplesPerClass {
            isCapturing = false
            statusMessage = "Done! Captured \(samplesForCurrent) quality-checked samples."
        } else {
            statusMessage = "Captured sample \(samplesForCurrent) of \(Self.targetSamplesPerClass) (\(currentVariation.rawValue))."
        }
    }

    private func advanceOrFinish() {
        isCapturing = false
        recentFrames = []
        if stepIndex + 1 < Self.enrollmentOrder.count {
            stepIndex += 1
            statusMessage = "Press Start Capturing when you're ready."
            statusIsError = false
        } else {
            let profile = EnrollmentProfile(mirrorX: appState.tracker.mirrorX, samples: samples)
            if profile.isUsable {
                enrollmentStore.save(profile)
                settingsStore.settings.recognitionMode = .personal
                onComplete(true)
            } else {
                onComplete(false)
            }
        }
    }
}
