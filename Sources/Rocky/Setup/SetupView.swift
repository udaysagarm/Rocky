import SwiftUI
import AppKit
import Combine
import RockyCore

/// Guided, animated, resumable first-launch setup flow (spec §3).
struct SetupView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settingsStore: SettingsStore
    var onOpenEnrollment: () -> Void
    var onFinished: () -> Void

    @State private var step: SetupStep
    @State private var permissionTimer: Timer?

    // Step 4: activation test state
    @State private var testActive = false
    @State private var didActivateOnce = false
    @State private var didDeactivateOnce = false

    // Step 5: hand position check
    @State private var handStableTicks = 0
    @State private var handPositionPassed = false

    // Step 6: gesture lesson state
    @State private var lessonPassed = false
    @State private var lessonFeedback: String? = nil
    @State private var lessonFeedbackIsError = false
    @State private var lessonVolumeDelta: Double = 0
    @State private var lessonScrollDelta: Double = 0

    // Step 7: Try it for real sandbox state
    @State private var sandboxPlaying = false
    @State private var sandboxTrackIndex = 0
    @State private var sandboxPositionSec = 45
    @State private var sandboxVolume: Double = 0.55
    @State private var sandboxScrollOffset: CGFloat = 0
    @State private var sandboxLastBadge: String = "Try any gesture!"

    private let sandboxTracks = [
        ("Neon Horizon", "Synthwave Lab"),
        ("Morning Coffee Beats", "Lo-Fi Collective"),
        ("Midnight Drive", "Analog Dreams"),
    ]

    init(appState: AppState, settingsStore: SettingsStore, onOpenEnrollment: @escaping () -> Void, onFinished: @escaping () -> Void) {
        self.appState = appState
        self.settingsStore = settingsStore
        self.onOpenEnrollment = onOpenEnrollment
        self.onFinished = onFinished
        _step = State(initialValue: settingsStore.settings.setupStep)
    }

    private var reducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || settingsStore.settings.animationIntensity != .full
    }

    var body: some View {
        VStack(spacing: 0) {
            progressHeader
            Divider()
            ScrollView {
                VStack(spacing: 18) {
                    stepContent
                }
                .padding(24)
            }
            Divider()
            footerBar
        }
        .frame(width: 640, height: 590)
        .onAppear { syncStepSideEffects(step) }
        .onDisappear {
            stopPermissionTimer()
            appState.isTestingActivationInSetup = false
            appState.setSetupCameraActive(false)
            appState.activation.cancelRecording()
        }
        .onChange(of: step) { _, newStep in
            settingsStore.settings.setupStep = newStep
            syncStepSideEffects(newStep)
        }
        .onReceive(appState.activationTestSubject) { out in
            handleActivationTest(out)
        }
        .onReceive(appState.gestureEventSubject) { ev in
            handleLiveEvent(ev)
        }
    }

    // MARK: - Header & Footer

    private var progressHeader: some View {
        let idx = SetupStep.allCases.firstIndex(of: step) ?? 0
        let total = SetupStep.allCases.count - 1
        return HStack(spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(Color.accentColor)
            Text("\(Brand.name) Setup")
                .font(.headline)
            Spacer()
            Text("Step \(idx + 1) of \(total + 1)")
                .font(.caption)
                .foregroundStyle(.secondary)
            ProgressView(value: Double(idx), total: Double(total))
                .frame(width: 110)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var footerBar: some View {
        HStack {
            if step != .welcome && step != .done {
                Button("Back") { goBack() }
                    .keyboardShortcut(.cancelAction)
            }
            if step == .camera && !appState.cameraAuthorized {
                Button("Quit \(Brand.name)") { NSApp.terminate(nil) }
            }
            Spacer()
            if currentLesson != nil && !lessonPassed {
                // Visible but not emphasised Skip option (spec §3 step 6)
                Button("Skip this gesture") { goNext() }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 8)
            }
            primaryButton
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch step {
        case .welcome:
            Button("Start Setup") { goNext() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        case .camera:
            Button("Continue") { goNext() }
                .buttonStyle(.borderedProminent)
                .disabled(!appState.cameraAuthorized)
                .keyboardShortcut(.defaultAction)
        case .accessibility:
            Button("Continue") { goNext() }
                .buttonStyle(.borderedProminent)
                .disabled(!appState.accessibilityAuthorized)
                .keyboardShortcut(.defaultAction)
        case .activation:
            Button("Continue") { goNext() }
                .buttonStyle(.borderedProminent)
                .disabled(!(didActivateOnce && didDeactivateOnce))
                .keyboardShortcut(.defaultAction)
        case .handPosition:
            Button("Continue") { goNext() }
                .buttonStyle(.borderedProminent)
                .disabled(!handPositionPassed)
                .keyboardShortcut(.defaultAction)
        case .lessonPlay, .lessonPause, .lessonVolume, .lessonSeek, .lessonTrack, .lessonScroll:
            Button("Next") { goNext() }
                .buttonStyle(.borderedProminent)
                .disabled(!lessonPassed)
                .keyboardShortcut(.defaultAction)
        case .tryIt:
            Button("Finish Setup") { goNext() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        case .done:
            Button(Brand.finishLine) {
                settingsStore.settings.setupCompleted = true
                settingsStore.settings.setupStep = .done
                onFinished()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Step Views

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .welcome:
            welcomeStep
        case .camera:
            cameraPermissionStep
        case .accessibility:
            accessibilityPermissionStep
        case .activation:
            activationStep
        case .handPosition:
            handPositionStep
        case .lessonPlay:
            gestureLessonStep(.play)
        case .lessonPause:
            gestureLessonStep(.pause)
        case .lessonVolume:
            gestureLessonStep(.volume)
        case .lessonSeek:
            gestureLessonStep(.seek)
        case .lessonTrack:
            gestureLessonStep(.trackSkip)
        case .lessonScroll:
            gestureLessonStep(.scroll)
        case .tryIt:
            tryItStep
        case .done:
            doneStep
        }
    }

    private var welcomeStep: some View {
        VStack(spacing: 18) {
            Text("Welcome to \(Brand.name)")
                .font(.largeTitle.bold())
            Text(Brand.tagline)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            GestureLessonAnimationView(lesson: .play, reducedMotion: reducedMotion)
                .frame(maxWidth: 420)

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                Text(Brand.privacyPromise)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.green.opacity(0.08)))
        }
    }

    private var cameraPermissionStep: some View {
        let status = CameraManager.authorization
        return VStack(spacing: 18) {
            Image(systemName: appState.cameraAuthorized ? "checkmark.circle.fill" : "camera.fill")
                .font(.system(size: 46))
                .foregroundStyle(appState.cameraAuthorized ? .green : Color.accentColor)

            Text("Camera Access")
                .font(.title.bold())
            Text("The camera watches for your hand gestures.")
                .font(.title3)
                .foregroundStyle(.secondary)

            Text(Brand.privacyPromise)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            if appState.cameraAuthorized {
                Label("Camera access granted", systemImage: "checkmark.seal.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
            } else if status == .notDetermined {
                Button("Allow Camera Access") {
                    CameraManager.requestAccess { _ in
                        appState.refreshPermissions()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                VStack(spacing: 10) {
                    Text("Camera access is currently off in System Settings.")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    Text("1. Click Open Camera Settings below.\n2. Find \(Brand.name) in the list and turn the switch on.\n3. Return here — setup will continue automatically.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                    Button("Open Camera Settings") {
                        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.1)))
            }
        }
    }

    private var accessibilityPermissionStep: some View {
        VStack(spacing: 18) {
            Image(systemName: appState.accessibilityAuthorized ? "checkmark.circle.fill" : "accessibility")
                .font(.system(size: 46))
                .foregroundStyle(appState.accessibilityAuthorized ? .green : Color.accentColor)

            Text("Accessibility Access")
                .font(.title.bold())
            Text("Accessibility lets \(Brand.name) press media keys, listen for your activation shortcut, and scroll for you.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            if appState.accessibilityAuthorized {
                Label("Accessibility access granted", systemImage: "checkmark.seal.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
            } else {
                VStack(spacing: 12) {
                    Text("1. Click Open Accessibility Settings below.\n2. Turn on the switch next to \(Brand.name) (click + if it isn't listed yet).\n3. Return here — setup detects it automatically.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button("Request Access") {
                            _ = ActionExecutor.promptAccessibilityIfNeeded()
                            appState.refreshPermissions()
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Open Accessibility Settings") {
                            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.08)))
            }
        }
    }

    private var activationStep: some View {
        let sc = settingsStore.settings.activationShortcut
        let mode = settingsStore.settings.activationMode
        let warning = ShortcutDisplay.conflictWarning(for: sc, mode: mode)

        return VStack(spacing: 14) {
            Text("Choose How to Activate \(Brand.name)")
                .font(.title2.bold())
            Text("Record a key or combination, pick how it behaves, then try turning gesture mode on and off once.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    ForEach(Array(ShortcutDisplay.keyCaps(for: sc).enumerated()), id: \.offset) { idx, cap in
                        if idx > 0 { Text("+").foregroundStyle(.secondary) }
                        KeyCapView(label: cap, highlighted: true)
                    }
                }
                Button(appState.activation.isRecording ? "Press a key… (Esc to cancel)" : "Record Shortcut") {
                    if appState.activation.isRecording {
                        appState.activation.cancelRecording()
                    } else {
                        appState.activation.beginRecording { recorded in
                            settingsStore.settings.activationShortcut = recorded
                            if !recorded.availability(of: settingsStore.settings.activationMode).allowed {
                                settingsStore.settings.activationMode = .toggle
                            }
                            resetActivationTest()
                        }
                    }
                }
                .buttonStyle(.bordered)
            }

            // Mode picker with availability explanations
            VStack(alignment: .leading, spacing: 6) {
                ForEach(ActivationMode.allCases) { m in
                    let avail = sc.availability(of: m)
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: mode == m ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(avail.allowed ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title).font(.callout.weight(.semibold))
                            Text(avail.allowed ? m.explanation : (avail.reason ?? ""))
                                .font(.caption)
                                .foregroundStyle(avail.allowed ? Color.secondary : Color.orange)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .opacity(avail.allowed ? 1 : 0.55)
                    .onTapGesture {
                        guard avail.allowed else { return }
                        settingsStore.settings.activationMode = m
                        resetActivationTest()
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))

            if let warning {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(warning).font(.caption).foregroundStyle(.primary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
            }

            AnimatedKeyboardView(shortcut: sc, mode: mode, reducedMotion: reducedMotion)

            // Live test box
            HStack(spacing: 12) {
                Image(systemName: (didActivateOnce && didDeactivateOnce) ? "checkmark.circle.fill" : (testActive ? "hand.raised.fill" : "keyboard"))
                    .font(.title2)
                    .foregroundStyle((didActivateOnce && didDeactivateOnce) ? .green : (testActive ? .blue : .secondary))
                VStack(alignment: .leading, spacing: 2) {
                    if didActivateOnce && didDeactivateOnce {
                        Text("Great! You turned gesture mode on and off.")
                            .font(.callout.weight(.semibold)).foregroundStyle(.green)
                    } else if testActive {
                        Text("Gesture mode is ON — now turn it off to continue.")
                            .font(.callout.weight(.semibold)).foregroundStyle(.blue)
                    } else {
                        Text("Try it now: \(ShortcutDisplay.summary(for: sc, mode: mode))")
                            .font(.callout.weight(.semibold))
                    }
                }
                Spacer()
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill((didActivateOnce && didDeactivateOnce) ? Color.green.opacity(0.12) : Color.primary.opacity(0.05)))
        }
    }

    private var handPositionStep: some View {
        VStack(spacing: 14) {
            Text("Hand Position Check")
                .font(.title2.bold())
            Text("Hold one hand up inside the frame so \(Brand.name) can see your fingers clearly.")
                .font(.callout)
                .foregroundStyle(.secondary)

            CameraPreviewView(appState: appState, showHandGuide: true, showDebugOverlay: settingsStore.settings.developerDebug)
                .frame(height: 270)

            HStack(spacing: 10) {
                Image(systemName: handPositionPassed ? "checkmark.circle.fill" : (appState.latestQuality == .ok ? "hand.raised.fill" : "exclamationmark.circle"))
                    .foregroundStyle(handPositionPassed ? .green : (appState.latestQuality == .ok ? .green : .orange))
                    .font(.title3)
                Text(handPositionPassed ? "Hand tracked reliably! Ready to learn the gestures." : appState.latestQuality.message)
                    .font(.callout.weight(.semibold))
                Spacer()
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(handPositionPassed ? Color.green.opacity(0.12) : Color.primary.opacity(0.05)))

            Text("This camera preview exists only in setup and practice mode; video is never recorded.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: appState.latestQuality) { _, q in
            guard step == .handPosition else { return }
            if q == .ok {
                handStableTicks += 1
                if handStableTicks >= 3 { handPositionPassed = true }
            }
        }
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
            guard step == .handPosition else { return }
            if appState.latestQuality == .ok {
                handStableTicks += 1
                if handStableTicks >= 4 { handPositionPassed = true }
            } else if !handPositionPassed {
                handStableTicks = max(0, handStableTicks - 1)
            }
        }
    }

    private func gestureLessonStep(_ lesson: GestureLesson) -> some View {
        VStack(spacing: 14) {
            Text("Learn: \(lesson.title)")
                .font(.title2.bold())
            Text(lesson.instruction)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 14) {
                // Teaching animation on the left
                VStack(spacing: 6) {
                    Text("Watch").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    GestureLessonAnimationView(lesson: lesson, reducedMotion: reducedMotion)
                }
                .frame(maxWidth: .infinity)

                // Live camera practice on the right
                VStack(spacing: 6) {
                    Text("Try it now").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    CameraPreviewView(appState: appState, showHandGuide: false, showDebugOverlay: settingsStore.settings.developerDebug)
                        .frame(height: 150)
                }
                .frame(maxWidth: .infinity)
            }

            // Live detected pose reflection + specific feedback (spec §5.2)
            HStack(spacing: 14) {
                VectorHandView(
                    pose: appState.stablePose,
                    filled: appState.latestHand != nil,
                    accent: lessonPassed ? .green : (appState.latestHand != nil ? .accentColor : .secondary),
                    size: 46
                )
                VStack(alignment: .leading, spacing: 3) {
                    if lessonPassed {
                        Label("Nice! \(lesson.title) detected.", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .foregroundStyle(.green)
                    } else if let fb = lessonFeedback {
                        Text(fb)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(lessonFeedbackIsError ? .orange : .primary)
                    } else {
                        Text(appState.latestHand == nil ? "Show your hand to the camera…" : "Seeing: \(appState.stablePose.label)")
                            .font(.callout.weight(.medium))
                    }
                    if lesson == .trackSkip && appState.holdFraction > 0 && !lessonPassed {
                        ProgressView(value: appState.holdFraction)
                            .frame(width: 180)
                    }
                }
                Spacer()
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(lessonPassed ? Color.green.opacity(0.12) : Color.primary.opacity(0.05)))
        }
    }

    private var tryItStep: some View {
        let track = sandboxTracks[sandboxTrackIndex % sandboxTracks.count]
        return VStack(spacing: 14) {
            Text("Try It for Real")
                .font(.title2.bold())
            Text("Test all six gestures right here with live feedback before finishing.")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 14) {
                CameraPreviewView(appState: appState, showHandGuide: false, showDebugOverlay: settingsStore.settings.developerDebug)
                    .frame(width: 240, height: 180)

                VStack(spacing: 10) {
                    // Mock media card
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: sandboxPlaying ? "play.circle.fill" : "pause.circle.fill")
                                .font(.title)
                                .foregroundStyle(sandboxPlaying ? .green : .orange)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.0).font(.headline)
                                Text(track.1).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(String(format: "%d:%02d", sandboxPositionSec / 60, sandboxPositionSec % 60))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: Double(sandboxPositionSec % 180), total: 180)
                        HStack(spacing: 6) {
                            Image(systemName: "speaker.wave.2.fill").font(.caption).foregroundStyle(.blue)
                            ProgressView(value: sandboxVolume)
                            Text("\(Int(round(sandboxVolume * 100)))%").font(.caption.monospacedDigit())
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.05)))

                    // Mock scrollable box
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Two-finger scroll test").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ZStack {
                            RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04))
                            VStack(spacing: 6) {
                                ForEach(1...8, id: \.self) { i in
                                    HStack {
                                        Circle().fill(Color.indigo.opacity(0.6)).frame(width: 6, height: 6)
                                        Text("Scrollable item \(i)").font(.caption)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10)
                                }
                            }
                            .offset(y: sandboxScrollOffset)
                        }
                        .frame(height: 66)
                        .clipped()
                    }
                }
            }

            HStack {
                Image(systemName: "sparkles").foregroundStyle(Color.accentColor)
                Text(sandboxLastBadge).font(.callout.weight(.semibold))
                Spacer()
                Button("Personalize Gestures (Recommended)") {
                    onOpenEnrollment()
                }
                .buttonStyle(.bordered)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.09)))
        }
    }

    private var doneStep: some View {
        let sc = settingsStore.settings.activationShortcut
        let mode = settingsStore.settings.activationMode
        return VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 50))
                .foregroundStyle(.green)

            Text(Brand.finishLine)
                .font(.largeTitle.bold())

            Text("\(Brand.name) is ready in your menu bar.")
                .font(.title3)
                .foregroundStyle(.secondary)

            AnimatedKeyboardView(shortcut: sc, mode: mode, reducedMotion: reducedMotion)
                .frame(maxWidth: 440)

            VStack(alignment: .leading, spacing: 6) {
                if mode == .hold {
                    Label("Release your shortcut anytime to turn gesture mode and the camera off.", systemImage: "camera.metering.none")
                } else {
                    let autoOff = settingsStore.settings.autoOffSeconds.map { "\($0) seconds" } ?? "manually"
                    Label("Turn gesture mode off with the same shortcut, from the menu bar, or automatically after \(autoOff) with no hand visible.", systemImage: "camera.metering.none")
                }
                Label("Open Practice Mode or Settings anytime from the \(Brand.name) icon in your menu bar.", systemImage: "menubar.rectangle")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
        }
    }

    // MARK: - Helpers & Event Handling

    private var currentLesson: GestureLesson? {
        switch step {
        case .lessonPlay: return .play
        case .lessonPause: return .pause
        case .lessonVolume: return .volume
        case .lessonSeek: return .seek
        case .lessonTrack: return .trackSkip
        case .lessonScroll: return .scroll
        default: return nil
        }
    }

    private func goNext() {
        let all = SetupStep.allCases
        if let i = all.firstIndex(of: step), i + 1 < all.count {
            step = all[i + 1]
        }
    }

    private func goBack() {
        let all = SetupStep.allCases
        if let i = all.firstIndex(of: step), i > 0 {
            step = all[i - 1]
        }
    }

    private func resetActivationTest() {
        testActive = false
        didActivateOnce = false
        didDeactivateOnce = false
    }

    private func syncStepSideEffects(_ s: SetupStep) {
        stopPermissionTimer()
        appState.isTestingActivationInSetup = (s == .activation)
        if s != .activation { appState.activation.cancelRecording() }

        let needsCamera = (s == .handPosition || currentLesson != nil || s == .tryIt)
        appState.setSetupCameraActive(needsCamera)

        if s == .camera || s == .accessibility {
            appState.refreshPermissions()
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { _ in
                Task { @MainActor in appState.refreshPermissions() }
            }
        }

        // Reset per-step state
        handStableTicks = 0
        handPositionPassed = false
        lessonPassed = false
        lessonFeedback = nil
        lessonFeedbackIsError = false
        lessonVolumeDelta = 0
        lessonScrollDelta = 0
    }

    private func stopPermissionTimer() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    private func handleActivationTest(_ out: ActivationOutput) {
        guard step == .activation else { return }
        switch out {
        case .toggle:
            testActive.toggle()
            if testActive { didActivateOnce = true } else if didActivateOnce { didDeactivateOnce = true }
        case .holdBegan:
            testActive = true
            didActivateOnce = true
        case .holdEnded:
            if testActive {
                testActive = false
                didDeactivateOnce = true
            }
        }
    }

    private func handleLiveEvent(_ ev: GestureEvent) {
        if let lesson = currentLesson {
            handleLessonEvent(ev, for: lesson)
        } else if step == .tryIt {
            handleSandboxEvent(ev)
        }
    }

    private func handleLessonEvent(_ ev: GestureEvent, for lesson: GestureLesson) {
        if lessonPassed { return }
        switch (lesson, ev) {
        case (.play, .play):
            lessonPassed = true
        case (.pause, .pause):
            lessonPassed = true
        case (.volume, .volumeChanged(let dy)):
            lessonVolumeDelta += abs(dy)
            if lessonVolumeDelta > 0.06 { lessonPassed = true }
            else { lessonFeedback = "Pinch detected — keep moving your hand up or down."; lessonFeedbackIsError = false }
        case (.seek, .seek(let dir)):
            lessonFeedback = dir == .right ? "Pinch-seek right (+\(settingsStore.settings.seekSeconds)s)" : "Pinch-seek left (-\(settingsStore.settings.seekSeconds)s)"
            lessonPassed = true
        case (.seek, .pinchAxisLockedVertical):
            lessonFeedback = "Locked to vertical volume — release pinch, re-pinch, and move horizontally left or right."
            lessonFeedbackIsError = true
        case (.seek, .notSure(.pinchNotClosed)):
            lessonFeedback = "Touch your thumb and index fingertip together before moving sideways."
            lessonFeedbackIsError = true
        case (.trackSkip, .trackSkip(let dir)):
            lessonFeedback = dir == .right ? "Pointed right (Next track)" : "Pointed left (Previous track)"
            lessonPassed = true
        case (.scroll, .scrollChanged(let dy)):
            lessonScrollDelta += abs(dy)
            if lessonScrollDelta > 0.06 { lessonPassed = true }
            else { lessonFeedback = "Two fingers detected — keep moving up or down."; lessonFeedbackIsError = false }

        // Specific confusion feedback (spec §3 step 6 & §5.2)
        case (.play, .notSure(.transitionMovedSideways)):
            lessonFeedback = "Keep your hand in one place while opening it."
            lessonFeedbackIsError = true
        case (.pause, .pinchEngaged), (.pause, .volumeBegan):
            lessonFeedback = "That looked like a pinch. Curl all four fingers into a fist to pause."
            lessonFeedbackIsError = true
        case (.volume, .pinchAxisLockedHorizontal):
            lessonFeedback = "Locked to horizontal seek — release pinch, re-pinch, and move vertically up or down."
            lessonFeedbackIsError = true
        case (.volume, .notSure(.pinchNotClosed)):
            lessonFeedback = "I can see your hand, but your thumb needs to touch your index finger."
            lessonFeedbackIsError = true
        case (.volume, .scrollBegan):
            lessonFeedback = "That looked like two-finger scroll. Touch your thumb and index finger together for volume."
            lessonFeedbackIsError = true
        case (.trackSkip, .notSure(.pointNotHorizontal)):
            lessonFeedback = "Point your index finger sideways (left or right), not straight up."
            lessonFeedbackIsError = true
        case (.scroll, .pinchEngaged), (.scroll, .volumeBegan):
            lessonFeedback = "That looked like a pinch. Keep your thumb away and extend your index and middle fingers upward."
            lessonFeedbackIsError = true
        default:
            break
        }
    }

    private func handleSandboxEvent(_ ev: GestureEvent) {
        switch ev {
        case .play:
            sandboxPlaying = true
            sandboxLastBadge = "Play — music started"
        case .pause:
            sandboxPlaying = false
            sandboxLastBadge = "Pause — music paused"
        case .seek(let dir):
            let delta = settingsStore.settings.seekSeconds * (dir == .right ? 1 : -1)
            sandboxPositionSec = max(0, min(180, sandboxPositionSec + delta))
            sandboxLastBadge = dir == .right ? "Fast-forward +\(settingsStore.settings.seekSeconds)s" : "Rewind -\(settingsStore.settings.seekSeconds)s"
        case .trackSkip(let dir):
            sandboxTrackIndex = (sandboxTrackIndex + (dir == .right ? 1 : sandboxTracks.count - 1)) % sandboxTracks.count
            sandboxPositionSec = 0
            sandboxLastBadge = dir == .right ? "Next track" : "Previous track"
        case .volumeChanged(let dy):
            sandboxVolume = max(0, min(1, sandboxVolume + dy * 1.6))
            sandboxLastBadge = "Volume \(Int(round(sandboxVolume * 100)))%"
        case .scrollChanged(let dy):
            let sign: CGFloat = settingsStore.settings.invertScroll ? 1 : -1
            sandboxScrollOffset = max(-60, min(60, sandboxScrollOffset + CGFloat(dy) * 260 * sign))
            sandboxLastBadge = dy > 0 ? "Scrolling up" : "Scrolling down"
        default:
            break
        }
    }

    private func openSystemSettings(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
