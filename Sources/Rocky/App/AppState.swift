import Foundation
import SwiftUI
import AppKit
import AVFoundation
import Combine
import ServiceManagement
import RockyCore

enum AppStatus: Equatable {
    case idle
    case active
    case permissionProblem(String)
}

/// Central coordinator for Rocky (spec §8).
/// Owns camera lifecycle, tracking, gesture classification, action execution, activation, overlay, and auto-off.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    let settingsStore = SettingsStore.shared
    let enrollmentStore = EnrollmentStore.shared
    let camera = CameraManager()
    let tracker = HandTracker()
    let classifier = GestureClassifier()
    let actions = ActionExecutor()
    let overlay = OverlayController()
    let activation: ActivationManager
    let landmarkRecorder = LandmarkRecorder()

    @Published private(set) var isGestureModeActive = false
    @Published private(set) var isSetupCameraActive = false
    @Published private(set) var isPracticeActive = false
    @Published private(set) var isEnrollmentActive = false
    @Published private(set) var cameraRunning = false
    @Published private(set) var cameraError: CameraError?
    @Published private(set) var cameraAuthorized: Bool = (CameraManager.authorization == .authorized)
    @Published private(set) var accessibilityAuthorized: Bool = ActionExecutor.isAccessibilityTrusted

    // Live telemetry for Practice Mode & Setup lessons (updated on main queue only when setup/practice is open)
    @Published private(set) var latestHand: HandFrame?
    @Published private(set) var latestFeatures: PoseFeatures?
    @Published private(set) var latestQuality: TrackingQuality = .noHand
    @Published private(set) var latestBrightness: Double = 0.5
    @Published private(set) var classifierState: ClassifierState = .idle
    @Published private(set) var classifierReason: String = "idle"
    @Published private(set) var stablePose: HandPose = .unknown
    @Published private(set) var holdFraction: Double = 0
    @Published private(set) var pinchDebug: PinchDebugInfo = PinchDebugInfo()
    @Published private(set) var lastActionLabel: String = ""

    /// Stream of live gesture events for Setup lessons and Practice Mode.
    let gestureEventSubject = PassthroughSubject<GestureEvent, Never>()
    /// Stream of raw tracker outputs for Enrollment quality gating.
    let trackerOutputSubject = PassthroughSubject<TrackerOutput, Never>()
    /// Stream of activation outputs so Setup step 4 can verify the user activated & deactivated once.
    let activationTestSubject = PassthroughSubject<ActivationOutput, Never>()

    /// When true (during Setup step 4), activation shortcut toggles test feedback without requiring camera.
    var isTestingActivationInSetup = false
    /// When true in Practice Mode, gestures also trigger actions in the local test sandbox (never system-wide).
    var practiceTestActionsEnabled = true

    private var cancellables = Set<AnyCancellable>()
    private var noHandSince: Date?
    private var autoOffTimer: Timer?
    private var activeViaHold = false
    private var handCurrentlyVisible = false
    private var scrollDirectionSign: Int = 0
    private var scrollIdleReset: DispatchWorkItem?
    private var lastTooDarkShown = Date.distantPast
    private var pinchSeekRunningTotalSec: Int = 0

    var status: AppStatus {
        if !cameraAuthorized { return .permissionProblem("Camera permission needed") }
        if !accessibilityAuthorized { return .permissionProblem("Accessibility permission needed") }
        if let err = cameraError { return .permissionProblem(err.message) }
        return isGestureModeActive ? .active : .idle
    }

    private init() {
        let s = settingsStore.settings
        self.activation = ActivationManager(
            shortcut: s.activationShortcut,
            mode: s.activationMode,
            doublePressWindowMs: s.doublePressWindowMs
        )

        applySettings(s)
        wirePipeline()
        wireSystemLifecycle()

        settingsStore.$settings
            .dropFirst()
            .sink { [weak self] newSettings in
                self?.applySettings(newSettings)
            }
            .store(in: &cancellables)

        enrollmentStore.$profile
            .sink { [weak self] _ in
                self?.syncRecognitionProfile()
            }
            .store(in: &cancellables)
    }

    func start() {
        refreshPermissions()
        activation.startMonitoring()
        Diagnostics.shared.log("app", "\(Brand.name) \(Brand.version) started; cam=\(cameraAuthorized) ax=\(accessibilityAuthorized)")
    }

    func refreshPermissions() {
        let wasCam = cameraAuthorized
        let wasAX = accessibilityAuthorized
        cameraAuthorized = (CameraManager.authorization == .authorized)
        accessibilityAuthorized = ActionExecutor.isAccessibilityTrusted
        if cameraAuthorized && cameraError == .notAuthorized {
            cameraError = nil
        }
        if !wasCam && cameraAuthorized {
            updateCameraState()
            Diagnostics.shared.log("app", "camera permission granted")
        }
        // Re-register global key monitor as soon as Accessibility permission is granted so
        // shortcuts work in other apps without needing to relaunch Rocky.
        if !wasAX && accessibilityAuthorized {
            activation.startMonitoring()
            Diagnostics.shared.log("app", "accessibility granted — restarted global key monitor")
        }
    }

    // MARK: - Settings application

    private func applySettings(_ s: AppSettings) {
        let thresholds = s.thresholds
        tracker.thresholds = thresholds
        tracker.preferredHand = s.preferredHand
        classifier.update(thresholds: thresholds)
        syncRecognitionProfile()
        overlay.applySettings(s)
        activation.configure(
            shortcut: s.activationShortcut,
            mode: s.activationMode,
            doublePressWindowMs: s.doublePressWindowMs
        )
        applyLaunchAtLogin(s.launchAtLogin)
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
                } else {
                    if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
                }
            } catch {
                Diagnostics.shared.log("app", "launchAtLogin update skipped: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Gesture mode & camera lifecycle (privacy promise: camera OFF when idle)

    func toggleGestureMode(source: String = "shortcut") {
        if isGestureModeActive {
            deactivateGestureMode(reason: "\(source) toggle off")
        } else {
            activateGestureMode(viaHold: false, source: source)
        }
    }

    func activateGestureMode(viaHold: Bool, source: String = "shortcut") {
        refreshPermissions()
        if !cameraAuthorized {
            if CameraManager.authorization == .notDetermined {
                CameraManager.requestAccess { [weak self] ok in
                    self?.refreshPermissions()
                    if ok { self?.activateGestureMode(viaHold: viaHold, source: source) }
                }
                return
            }
            overlay.showPermissionProblem("Camera access needed — open Settings")
            Diagnostics.shared.log("app", "activation blocked: no camera permission (status=\(CameraManager.authorization.rawValue))")
            return
        }
        if !accessibilityAuthorized {
            overlay.showPermissionProblem("Accessibility access needed — open Settings")
            Diagnostics.shared.log("app", "activation blocked: no accessibility permission")
            return
        }
        guard !isGestureModeActive else { return }

        activeViaHold = viaHold
        isGestureModeActive = true
        handCurrentlyVisible = false
        noHandSince = Date()
        classifier.reset()
        tracker.reset()
        Diagnostics.shared.log("app", "gesture mode ON (\(source), hold=\(viaHold))")

        overlay.showActivating()
        updateCameraState()
        startAutoOffTimerIfNeeded()
    }

    func deactivateGestureMode(reason: String) {
        guard isGestureModeActive else { return }
        isGestureModeActive = false
        activeViaHold = false
        handCurrentlyVisible = false
        noHandSince = nil
        stopAutoOffTimer()
        classifier.reset()
        tracker.reset()
        Diagnostics.shared.log("app", "gesture mode OFF (\(reason))")

        overlay.showDeactivating()
        updateCameraState()
    }

    func setSetupCameraActive(_ active: Bool) {
        guard isSetupCameraActive != active else { return }
        isSetupCameraActive = active
        if active {
            classifier.reset()
            tracker.reset()
        }
        updateCameraState()
    }

    func setPracticeActive(_ active: Bool) {
        guard isPracticeActive != active else { return }
        isPracticeActive = active
        if active {
            refreshPermissions()
            classifier.reset()
            tracker.reset()
            if !cameraAuthorized && CameraManager.authorization == .notDetermined {
                CameraManager.requestAccess { [weak self] _ in
                    self?.refreshPermissions()
                }
            }
        }
        updateCameraState()
    }

    private func syncRecognitionProfile() {
        let mode = settingsStore.settings.recognitionMode
        if mode == .personal, let p = enrollmentStore.profile, p.isUsable {
            classifier.setPersonalProfile(p)
        } else {
            classifier.setPersonalProfile(nil)
            if mode == .personal && !enrollmentStore.isEnrolled {
                settingsStore.settings.recognitionMode = .standard
            }
        }
    }

    func setEnrollmentActive(_ active: Bool) {
        guard isEnrollmentActive != active else { return }
        isEnrollmentActive = active
        if active {
            refreshPermissions()
            classifier.reset()
            tracker.reset()
            if !cameraAuthorized && CameraManager.authorization == .notDetermined {
                CameraManager.requestAccess { [weak self] _ in
                    self?.refreshPermissions()
                }
            }
        }
        updateCameraState()
    }

    private func updateCameraState() {
        let shouldRun = isGestureModeActive || isSetupCameraActive || isPracticeActive || isEnrollmentActive
        if shouldRun {
            camera.start(preferredUniqueID: settingsStore.settings.cameraUniqueID)
        } else {
            camera.stop()
            latestHand = nil
            latestFeatures = nil
            latestQuality = .noHand
        }
    }

    // MARK: - Auto-off & searching hint timer

    private func startAutoOffTimerIfNeeded() {
        stopAutoOffTimer()
        autoOffTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.autoOffTick() }
        }
    }

    private func stopAutoOffTimer() {
        autoOffTimer?.invalidate()
        autoOffTimer = nil
        overlay.updateAutoOffCountdown(remaining: nil)
    }

    private func autoOffTick() {
        guard isGestureModeActive else { stopAutoOffTimer(); return }
        if handCurrentlyVisible {
            noHandSince = nil
            overlay.updateAutoOffCountdown(remaining: nil)
            return
        }
        let start = noHandSince ?? Date()
        noHandSince = start
        let elapsed = Date().timeIntervalSince(start)

        if elapsed >= 3.0 {
            overlay.showSearching(showHint: true)
        }

        // Hold mode has no auto-off; key release ends the session (spec §6.4).
        guard !activeViaHold, let timeout = settingsStore.settings.autoOffSeconds else {
            overlay.updateAutoOffCountdown(remaining: nil)
            return
        }
        let remaining = Double(timeout) - elapsed
        if remaining <= 0 {
            deactivateGestureMode(reason: "auto-off timeout (\(timeout)s)")
        } else if remaining <= 3.0 {
            overlay.updateAutoOffCountdown(remaining: remaining, total: min(3.0, Double(timeout)))
        } else {
            overlay.updateAutoOffCountdown(remaining: nil)
        }
    }

    // MARK: - Pipeline wiring

    private func wirePipeline() {
        activation.onOutput = { [weak self] output in
            guard let self else { return }
            if self.isTestingActivationInSetup {
                self.activationTestSubject.send(output)
                return
            }
            switch output {
            case .toggle:
                self.toggleGestureMode(source: "shortcut")
            case .holdBegan:
                self.activateGestureMode(viaHold: true, source: "hold")
            case .holdEnded:
                if self.activeViaHold {
                    self.deactivateGestureMode(reason: "hold key released")
                }
            }
        }

        camera.onRunningChanged = { [weak self] running in
            self?.cameraRunning = running
        }
        camera.onError = { [weak self] err in
            guard let self else { return }
            self.cameraError = err
            if let err, self.isGestureModeActive {
                self.overlay.showPermissionProblem(err.message)
                self.deactivateGestureMode(reason: "camera error: \(err.message)")
            }
        }

        classifier.onStateChange = { state, reason in
            Diagnostics.shared.log("classifier", "\(state.rawValue): \(reason)")
        }

        // Vision runs on camera's frameQueue; results hop to MainActor for UI + action execution.
        camera.onFrame = { [weak self] sampleBuffer in
            guard let self else { return }
            guard let output = self.tracker.process(sampleBuffer) else { return }
            Task { @MainActor [weak self] in
                self?.handleTrackerOutput(output)
            }
        }
    }

    private func handleTrackerOutput(_ output: TrackerOutput) {
        let events = classifier.process(output.hand, time: output.timestamp)

        // Publish telemetry when Setup, Practice, or Enrollment is visible.
        if isSetupCameraActive || isPracticeActive || isEnrollmentActive {
            latestHand = output.hand
            latestFeatures = classifier.lastFeatures
            latestQuality = output.quality
            latestBrightness = output.brightness
            classifierState = classifier.state
            classifierReason = classifier.lastReason
            stablePose = classifier.stablePose
            holdFraction = classifier.holdFraction
            pinchDebug = classifier.pinchDebug
            if isEnrollmentActive {
                trackerOutputSubject.send(output)
            }
            if landmarkRecorder.isRecording {
                landmarkRecorder.recordFrame(output: output, classifierState: classifier.state, events: events)
            }
        }

        if output.quality == .tooDark && isGestureModeActive && Date().timeIntervalSince(lastTooDarkShown) > 2.5 {
            lastTooDarkShown = Date()
            overlay.showTooDark()
        }

        for event in events {
            if isSetupCameraActive || isPracticeActive {
                gestureEventSubject.send(event)
            }
            if isGestureModeActive {
                handleLiveGestureEvent(event)
            }
        }
    }

    /// Executes real system actions and updates the live HUD from the exact same event (spec §9 step 8).
    private func handleLiveGestureEvent(_ event: GestureEvent) {
        let s = settingsStore.settings
        switch event {
        case .handFound:
            handCurrentlyVisible = true
            noHandSince = nil
            overlay.updateAutoOffCountdown(remaining: nil)
            overlay.showHandTracked(pose: classifier.stablePose)

        case .handLost:
            handCurrentlyVisible = false
            noHandSince = Date()
            overlay.showHandLost()

        case .poseChanged(let pose):
            if handCurrentlyVisible {
                overlay.showHandTracked(pose: pose)
            }

        case .play:
            let outcome = actions.performPlay()
            switch outcome {
            case .played:
                overlay.showFeedback(icon: "play.fill", label: "Play", accent: .green, pose: .open)
                lastActionLabel = "Play"
            case .alreadyPlaying:
                overlay.showFeedback(icon: "play.fill", label: "Already playing", accent: .neutral, pose: .open, holdDuration: 0.65)
            case .nothingPlaying:
                overlay.showFeedback(icon: "speaker.slash", label: "Nothing playing", accent: .neutral, pose: .open, holdDuration: 0.75)
            case .toggled:
                overlay.showFeedback(icon: "playpause.fill", label: "Play / Pause", accent: .green, pose: .open)
            case .permissionDenied:
                overlay.showPermissionProblem("Accessibility access needed")
            case .paused, .alreadyPaused:
                break
            }

        case .pause:
            let outcome = actions.performPause()
            switch outcome {
            case .paused:
                overlay.showFeedback(icon: "pause.fill", label: "Pause", accent: .orange, pose: .fist)
                lastActionLabel = "Pause"
            case .alreadyPaused:
                overlay.showFeedback(icon: "pause.fill", label: "Already paused", accent: .neutral, pose: .fist, holdDuration: 0.65)
            case .nothingPlaying:
                overlay.showFeedback(icon: "speaker.slash", label: "Nothing playing", accent: .neutral, pose: .fist, holdDuration: 0.75)
            case .toggled:
                overlay.showFeedback(icon: "playpause.fill", label: "Play / Pause", accent: .orange, pose: .fist)
            case .permissionDenied:
                overlay.showPermissionProblem("Accessibility access needed")
            case .played, .alreadyPlaying:
                break
            }

        case .pinchEngaged:
            pinchSeekRunningTotalSec = 0
            Diagnostics.shared.log("pinch", "PinchEngaged dist=\(String(format: "%.2f", classifier.pinchDebug.pinchDistance))")
            overlay.showPinchGrab()

        case .pinchAxisLockedVertical:
            Diagnostics.shared.log("pinch", "AxisLockedVertical (\(classifier.pinchDebug.axisDecision))")

        case .pinchAxisLockedHorizontal:
            pinchSeekRunningTotalSec = 0
            Diagnostics.shared.log("pinch", "AxisLockedHorizontal (\(classifier.pinchDebug.axisDecision))")
            overlay.showPinchSeek(totalSeconds: 0, direction: nil)

        case .pinchReleased:
            Diagnostics.shared.log("pinch", "NoPinch released (seekTotal=\(pinchSeekRunningTotalSec)s, volEvents=\(classifier.pinchDebug.volumeEventsEmitted))")
            overlay.endPinch()

        case .seek(let dir):
            if actions.performSeek(dir, seconds: s.seekSeconds) {
                let delta = dir == .right ? s.seekSeconds : -s.seekSeconds
                pinchSeekRunningTotalSec += delta
                let totalText = pinchSeekRunningTotalSec > 0 ? "+\(pinchSeekRunningTotalSec)s" : "\(pinchSeekRunningTotalSec)s"
                Diagnostics.shared.log("pinch", "seek emitted dir=\(dir.rawValue) step=\(delta)s runningTotal=\(totalText)")
                overlay.showPinchSeek(totalSeconds: pinchSeekRunningTotalSec, direction: dir)
                lastActionLabel = "Seek \(totalText)"
            } else {
                overlay.showPermissionProblem("Accessibility access needed")
            }

        case .holdProgress(let dir, let p):
            overlay.showHoldProgress(dir, progress: p)

        case .holdCancelled:
            if handCurrentlyVisible { overlay.showHandTracked(pose: classifier.stablePose) }

        case .trackSkip(let dir):
            if actions.performTrackSkip(dir) {
                let icon = dir == .right ? "forward.end.fill" : "backward.end.fill"
                let text = dir == .right ? "Next track" : "Previous track"
                overlay.showFeedback(icon: icon, label: text, accent: .teal)
                lastActionLabel = text
            } else {
                overlay.showPermissionProblem("Accessibility access needed")
            }

        case .volumeBegan:
            actions.beginVolume()
            overlay.showVolume(actions.currentSystemVolume())

        case .volumeChanged(let dy):
            let vol = actions.applyVolumeDelta(dy)
            Diagnostics.shared.log("pinch", String(format: "volumeChanged dy=%.3f vol=%.0f%%", dy, vol * 100))
            overlay.showVolume(vol)

        case .volumeEnded:
            overlay.endVolume()

        case .scrollBegan:
            scrollDirectionSign = 0
            overlay.showScroll(direction: 0)

        case .scrollChanged(let dy):
            if actions.performScroll(dy: dy, speed: s.scrollSpeed, invert: s.invertScroll) {
                scrollDirectionSign = dy > 0 ? 1 : -1
                overlay.showScroll(direction: scrollDirectionSign)
                scrollIdleReset?.cancel()
                let reset = DispatchWorkItem { [weak self] in
                    if case .scroll = self?.overlay.model.mode {
                        self?.overlay.showScroll(direction: 0)
                    }
                }
                scrollIdleReset = reset
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: reset)
            } else {
                overlay.showPermissionProblem("Accessibility access needed")
            }

        case .scrollEnded:
            scrollIdleReset?.cancel()
            overlay.endScroll()

        case .notSure(let nearMiss):
            let msg: String
            switch nearMiss {
            case .transitionMovedSideways: msg = "Not sure — open without moving sideways"
            case .transitionTooSlow: msg = "Not sure — try opening a bit quicker"
            case .pointNotHorizontal: msg = "Not sure — point sideways"
            case .pinchNotClosed: msg = "Not sure — touch thumb to index"
            }
            overlay.showNotSure(msg)
        }
    }

    // MARK: - System sleep / lid close / display sleep (spec §14)

    private func wireSystemLifecycle() {
        let nc = NSWorkspace.shared.notificationCenter
        let events: [NSNotification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        for name in events {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.deactivateGestureMode(reason: "system/display sleep")
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissions()
            }
        }
    }
}
