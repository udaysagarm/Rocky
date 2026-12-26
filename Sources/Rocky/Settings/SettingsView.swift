import SwiftUI
import AppKit
import AVFoundation
import RockyCore

/// Settings window organised in plain language (spec §7).
/// Every setting that affects gestures can be tested immediately in Practice Mode from the same screen.
struct SettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var enrollmentStore: EnrollmentStore = EnrollmentStore.shared
    var onOpenPractice: () -> Void
    var onOpenEnrollment: () -> Void
    var onRedoSetup: () -> Void

    @State private var confirmDeleteEnrollment = false

    private var reducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || settingsStore.settings.animationIntensity != .full
    }

    var body: some View {
        TabView {
            activationTab
                .tabItem { Label("Activation", systemImage: "keyboard") }
            gesturesTab
                .tabItem { Label("Gestures", systemImage: "hand.raised") }
            overlayTab
                .tabItem { Label("Overlay", systemImage: "rectangle.on.rectangle") }
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            privacyTab
                .tabItem { Label("Privacy", systemImage: "lock.shield") }
            aboutTab
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .padding(18)
        .frame(width: 560, height: 470)
        .onDisappear { appState.activation.cancelRecording() }
    }

    // MARK: - Activation

    private var activationTab: some View {
        let sc = settingsStore.settings.activationShortcut
        let mode = settingsStore.settings.activationMode
        let warning = ShortcutDisplay.conflictWarning(for: sc, mode: mode)

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Shortcut:").font(.headline)
                    HStack(spacing: 6) {
                        ForEach(Array(ShortcutDisplay.keyCaps(for: sc).enumerated()), id: \.offset) { i, cap in
                            if i > 0 { Text("+").foregroundStyle(.secondary) }
                            KeyCapView(label: cap, highlighted: true)
                        }
                    }
                    Spacer()
                    Button(appState.activation.isRecording ? "Press a key… (Esc)" : "Record Shortcut") {
                        if appState.activation.isRecording {
                            appState.activation.cancelRecording()
                        } else {
                            appState.activation.beginRecording { recorded in
                                settingsStore.settings.activationShortcut = recorded
                                if !recorded.availability(of: settingsStore.settings.activationMode).allowed {
                                    settingsStore.settings.activationMode = .toggle
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Activation mode").font(.headline)
                    ForEach(ActivationMode.allCases) { m in
                        let avail = sc.availability(of: m)
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: mode == m ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(avail.allowed ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(m.title).font(.callout.weight(.medium))
                                Text(avail.allowed ? m.explanation : (avail.reason ?? ""))
                                    .font(.caption)
                                    .foregroundStyle(avail.allowed ? Color.secondary : Color.orange)
                            }
                        }
                        .opacity(avail.allowed ? 1 : 0.55)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if avail.allowed { settingsStore.settings.activationMode = m }
                        }
                    }
                }

                if let warning {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(warning).font(.caption)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                }

                if mode == .doublePressToggle {
                    HStack {
                        Text("Double-press window")
                        Slider(
                            value: Binding(
                                get: { Double(settingsStore.settings.doublePressWindowMs) },
                                set: { settingsStore.settings.doublePressWindowMs = Int($0) }
                            ),
                            in: 200...600,
                            step: 25
                        )
                        Text("\(settingsStore.settings.doublePressWindowMs) ms")
                            .font(.caption.monospacedDigit())
                            .frame(width: 52, alignment: .trailing)
                    }
                }

                if mode != .hold {
                    Picker("Auto-off when no hand is visible", selection: Binding(
                        get: { settingsStore.settings.autoOffSeconds ?? -1 },
                        set: { settingsStore.settings.autoOffSeconds = ($0 < 0 ? nil : $0) }
                    )) {
                        Text("5 seconds").tag(5)
                        Text("10 seconds (Recommended)").tag(10)
                        Text("20 seconds").tag(20)
                        Text("30 seconds").tag(30)
                        Text("Never").tag(-1)
                    }
                } else {
                    Text("Hold mode has no auto-off — releasing the key ends gesture mode immediately.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                AnimatedKeyboardView(shortcut: sc, mode: mode, reducedMotion: reducedMotion)
            }
            .padding(4)
        }
    }

    // MARK: - Gestures

    private var gesturesTab: some View {
        let cameras = CameraManager.availableCameras()
        return Form {
            Section("Recognition Mode") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appState.classifier.isPersonalMode ? "Personal Mode (Enrolled)" : "Standard Mode (Rule-Based)")
                            .font(.headline)
                        if let updated = enrollmentStore.formattedUpdatedDate, let count = enrollmentStore.profile?.samples.count {
                            Text("Enrolled \(updated) (\(count) landmark samples). Rocky learns your hand gestures on your Mac.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Not enrolled yet. Calibrate with your own hand for more reliable recognition.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }

                if enrollmentStore.isEnrolled {
                    Picker("Active mode", selection: $settingsStore.settings.recognitionMode) {
                        ForEach(RecognitionMode.allCases) { m in Text(m.title).tag(m) }
                    }
                    .pickerStyle(.segmented)
                }

                HStack {
                    Button(enrollmentStore.isEnrolled ? "Recalibrate Gestures" : "Personalize Gestures…") {
                        onOpenEnrollment()
                    }
                    .buttonStyle(.borderedProminent)

                    if enrollmentStore.isEnrolled {
                        Button("Delete Enrollment Data", role: .destructive) {
                            confirmDeleteEnrollment = true
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Gesture sensitivity")
                        Spacer()
                        Text(sensitivityLabel).font(.caption).foregroundStyle(.secondary)
                    }
                    Slider(value: $settingsStore.settings.sensitivity, in: 0...1)
                    Text("Lower requires more deliberate movement (fewer accidental triggers); higher responds to gentler gestures.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Track-skip hold duration")
                        Spacer()
                        Text("\(settingsStore.settings.holdDurationMs) ms").font(.caption.monospacedDigit())
                    }
                    Slider(
                        value: Binding(
                            get: { Double(settingsStore.settings.holdDurationMs) },
                            set: { settingsStore.settings.holdDurationMs = Int($0) }
                        ),
                        in: 250...800,
                        step: 50
                    )
                    Text("How long to hold a left or right point before skipping tracks.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Picker("Seek amount (pinch left / right)", selection: $settingsStore.settings.seekSeconds) {
                    Text("5 seconds").tag(5)
                    Text("10 seconds").tag(10)
                    Text("15 seconds").tag(15)
                    Text("30 seconds").tag(30)
                }

                HStack {
                    Text("Scroll speed")
                    Slider(value: $settingsStore.settings.scrollSpeed, in: 0.4...2.0, step: 0.1)
                    Text(String(format: "%.1fx", settingsStore.settings.scrollSpeed))
                        .font(.caption.monospacedDigit())
                        .frame(width: 36, alignment: .trailing)
                }

                Toggle("Invert scroll direction", isOn: $settingsStore.settings.invertScroll)

                Picker("Preferred hand", selection: $settingsStore.settings.preferredHand) {
                    ForEach(HandPreference.allCases) { p in Text(p.title).tag(p) }
                }
                .pickerStyle(.segmented)

                if cameras.count > 1 {
                    Picker("Camera", selection: Binding(
                        get: { settingsStore.settings.cameraUniqueID ?? "" },
                        set: { settingsStore.settings.cameraUniqueID = $0.isEmpty ? nil : $0 }
                    )) {
                        Text("Automatic (Built-in)").tag("")
                        ForEach(cameras, id: \.uniqueID) { dev in
                            Text(dev.localizedName).tag(dev.uniqueID)
                        }
                    }
                }
            }

            Section {
                HStack {
                    Text("Want to test these changes right away?")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Practice Mode") { onOpenPractice() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .formStyle(.grouped)
        .alert("Delete personal enrollment data?", isPresented: $confirmDeleteEnrollment) {
            Button("Delete", role: .destructive) {
                enrollmentStore.deleteEnrollment()
                settingsStore.settings.recognitionMode = .standard
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes ~/Library/Application Support/Rocky/enrollment.json and switches Rocky back to Standard mode.")
        }
    }

    private var sensitivityLabel: String {
        let s = settingsStore.settings.sensitivity
        if s < 0.35 { return "Deliberate" }
        if s > 0.65 { return "Sensitive" }
        return "Balanced"
    }

    // MARK: - Overlay

    private var overlayTab: some View {
        Form {
            Picker("Overlay position", selection: $settingsStore.settings.overlayPosition) {
                ForEach(OverlayPosition.allCases) { p in Text(p.title).tag(p) }
            }

            Picker("Overlay size", selection: $settingsStore.settings.overlaySize) {
                ForEach(OverlaySize.allCases) { s in Text(s.title).tag(s) }
            }
            .pickerStyle(.segmented)

            Picker("Animation intensity", selection: $settingsStore.settings.animationIntensity) {
                ForEach(AnimationIntensity.allCases.reversed()) { a in Text(a.title).tag(a) }
            }
            .pickerStyle(.segmented)

            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                Text("macOS Reduce Motion is on, so \(Brand.name) automatically uses gentle fades.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Toggle("Show text labels on overlay", isOn: $settingsStore.settings.showOverlayLabels)

            HStack {
                Spacer()
                Button("Preview Overlay") {
                    appState.overlay.showFeedback(icon: "play.fill", label: "Play", accent: .green, pose: .open, holdDuration: 1.4)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if !appState.isGestureModeActive { appState.overlay.showDeactivating() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .alert("Delete personal enrollment data?", isPresented: $confirmDeleteEnrollment) {
            Button("Delete", role: .destructive) {
                enrollmentStore.deleteEnrollment()
                settingsStore.settings.recognitionMode = .standard
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes ~/Library/Application Support/Rocky/enrollment.json and switches Rocky back to Standard mode.")
        }
    }

    // MARK: - General

    private var generalTab: some View {
        Form {
            Toggle("Launch \(Brand.name) at login", isOn: $settingsStore.settings.launchAtLogin)

            Picker("Menu-bar icon style", selection: $settingsStore.settings.menuBarIconStyle) {
                ForEach(MenuBarIconStyle.allCases) { s in Text(s.title).tag(s) }
            }

            Section {
                HStack {
                    Button("Open Practice Mode") { onOpenPractice() }
                    Button("Redo Setup") { onRedoSetup() }
                    Spacer()
                    Button("Reset Settings") { settingsStore.resetToDefaults() }
                }
            }
        }
        .formStyle(.grouped)
        .alert("Delete personal enrollment data?", isPresented: $confirmDeleteEnrollment) {
            Button("Delete", role: .destructive) {
                enrollmentStore.deleteEnrollment()
                settingsStore.settings.recognitionMode = .standard
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes ~/Library/Application Support/Rocky/enrollment.json and switches Rocky back to Standard mode.")
        }
    }

    // MARK: - Privacy

    private var privacyTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.title)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Privacy by Design").font(.headline)
                    Text(Brand.privacyPromise)
                        .font(.callout).foregroundStyle(.secondary)
                    Text("Personal enrollment and evaluation store hand-landmark coordinates only, locally in Application Support, never images or video, and can be deleted in one click. No cloud sync, no analytics, and no network calls.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.green.opacity(0.08)))

            GroupBox("Permissions") {
                VStack(spacing: 12) {
                    HStack {
                        Image(systemName: appState.cameraAuthorized ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(appState.cameraAuthorized ? .green : .orange)
                        Text("Camera").font(.callout.weight(.semibold))
                        Spacer()
                        Text(appState.cameraAuthorized ? "Allowed" : "Not allowed")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Review in System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    Divider()
                    HStack {
                        Image(systemName: appState.accessibilityAuthorized ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(appState.accessibilityAuthorized ? .green : .orange)
                        Text("Accessibility").font(.callout.weight(.semibold))
                        Spacer()
                        Text(appState.accessibilityAuthorized ? "Allowed" : "Not allowed")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Review in System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                .padding(8)
            }
            Spacer()
        }
        .padding(4)
        .onAppear { appState.refreshPermissions() }
    }

    // MARK: - About

    private var aboutTab: some View {
        VStack(spacing: 16) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 48))
                .foregroundStyle(Color.accentColor)
            Text(Brand.name).font(.title.bold())
            Text("Version \(Brand.version) (\(Brand.build))").font(.callout).foregroundStyle(.secondary)
            Text(Brand.tagline).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)

            Divider().padding(.vertical, 4)

            Button("Export Diagnostic Logs…") {
                Diagnostics.shared.export()
            }
            Text("Diagnostic logs contain state transitions and numbers only — never images or video.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(16)
    }
}
