import SwiftUI
import RockyCore

/// Practice Mode & Calibration Workbench (spec §3 Practice mode & Milestone 2).
/// Shows camera preview with hand guide, animated gesture library, live detection feedback
/// without triggering real system actions (or inside the local test area), and a developer
/// debug toggle for hand-joint points and classifier state/threshold readouts.
struct PracticeModeView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var recorder: LandmarkRecorder = AppState.shared.landmarkRecorder

    @State private var selectedLesson: GestureLesson = .play
    @State private var testAreaEnabled = true
    @State private var recentLog: [String] = []
    @State private var confirmDeleteRecordings = false

    // Local test sandbox state
    @State private var playing = false
    @State private var trackIdx = 0
    @State private var positionSec = 30
    @State private var volume: Double = 0.6
    @State private var scrollOffset: CGFloat = 0

    private let tracks = ["Track 1 — Solar Flare", "Track 2 — Rainy Window", "Track 3 — Velvet Echo"]

    private var reducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || settingsStore.settings.animationIntensity != .full
    }

    var body: some View {
        HSplitView {
            // Left: Animated gesture library
            VStack(alignment: .leading, spacing: 10) {
                Text("Gesture Library")
                    .font(.headline)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)

                List(GestureLesson.allCases, selection: $selectedLesson) { lesson in
                    HStack(spacing: 10) {
                        VectorHandView(pose: iconPose(for: lesson), accent: .accentColor, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lesson.title).font(.callout.weight(.semibold))
                            Text(lesson.shortActionLabel).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .tag(lesson)
                }
                .listStyle(.sidebar)
            }
            .frame(minWidth: 210, maxWidth: 240)

            // Right: Live camera preview + selected lesson animation + test sandbox + debug toggle
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Practice Mode").font(.title2.bold())
                            Text("Practise safely here — gestures never affect other apps while in Practice Mode.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Debug joints & thresholds", isOn: $settingsStore.settings.developerDebug)
                            .toggleStyle(.switch)
                            .font(.caption)
                    }

                    // Camera preview + live pose indicator
                    HStack(alignment: .top, spacing: 14) {
                        CameraPreviewView(
                            appState: appState,
                            showHandGuide: true,
                            showDebugOverlay: settingsStore.settings.developerDebug
                        )
                        .frame(height: 250)

                        VStack(spacing: 12) {
                            GestureLessonAnimationView(lesson: selectedLesson, reducedMotion: reducedMotion)
                                .frame(width: 240)

                            HStack(spacing: 10) {
                                VectorHandView(pose: appState.stablePose, filled: appState.latestHand != nil, accent: .green, size: 38)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(appState.latestHand == nil ? "No hand seen" : appState.stablePose.label)
                                        .font(.callout.weight(.semibold))
                                    Text(appState.latestQuality.message)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(10)
                            .frame(width: 240)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
                        }
                    }

                    // Test sandbox toggle & card
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Enable live test area (local only)", isOn: $testAreaEnabled)
                            .font(.callout.weight(.semibold))

                        if testAreaEnabled {
                            HStack(spacing: 14) {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Image(systemName: playing ? "play.circle.fill" : "pause.circle.fill")
                                            .font(.title2).foregroundStyle(playing ? .green : .orange)
                                        Text(tracks[trackIdx]).font(.callout.weight(.semibold))
                                        Spacer()
                                        Text(String(format: "%d:%02d", positionSec / 60, positionSec % 60))
                                            .font(.caption.monospacedDigit())
                                    }
                                    ProgressView(value: Double(positionSec % 180), total: 180)
                                    HStack {
                                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(.blue)
                                        ProgressView(value: volume)
                                        Text("\(Int(round(volume * 100)))%").font(.caption.monospacedDigit())
                                    }
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.05)))

                                ZStack {
                                    RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.05))
                                    VStack(spacing: 5) {
                                        ForEach(1...7, id: \.self) { i in
                                            Text("Scroll line \(i)").font(.caption)
                                        }
                                    }
                                    .offset(y: scrollOffset)
                                }
                                .frame(width: 170, height: 84)
                                .clipped()
                            }
                        }
                    }

                    // Developer / Debug: Landmark Recorder (Phase 0)
                    if settingsStore.settings.developerDebug {
                        landmarkRecorderPanel
                    }

                    // Recent detections
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Recent Detections").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        if recentLog.isEmpty {
                            Text("Perform any gesture in front of the camera to see detections here.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            ForEach(recentLog.prefix(5), id: \.self) { line in
                                Text(line).font(.system(size: 11, design: .monospaced))
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                }
                .padding(18)
            }
        }
        .frame(minWidth: 780, minHeight: 540)
        .onAppear {
            appState.setPracticeActive(true)
            recorder.refreshSavedCounts()
        }
        .onDisappear {
            if recorder.isRecording { _ = recorder.stopAndSave() }
            appState.setPracticeActive(false)
        }
        .onReceive(appState.gestureEventSubject) { ev in
            handleEvent(ev)
        }
    }

    private var landmarkRecorderPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Landmark Recorder (Landmarks Only — No Video)", systemImage: recorder.isRecording ? "record.circle.fill" : "record.circle")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(recorder.isRecording ? .red : .primary)
                Spacer()
                if recorder.isRecording {
                    Text(String(format: "REC  %d frames  (%.1fs)", recorder.recordedFrameCount, recorder.recordedDuration))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.red)
                }
            }

            HStack(spacing: 10) {
                Picker("Label", selection: $recorder.selectedLabel) {
                    ForEach(GestureLabel.allCases) { g in
                        Text(g.displayName).tag(g)
                    }
                }
                .disabled(recorder.isRecording)
                .frame(maxWidth: 250)

                TextField("Session ID (e.g. 2026-12-26-s1)", text: $recorder.sessionId)
                    .textFieldStyle(.roundedBorder)
                    .disabled(recorder.isRecording)
                    .frame(maxWidth: 160)

                TextField("Notes (lighting, distance…)", text: $recorder.notes)
                    .textFieldStyle(.roundedBorder)
                    .disabled(recorder.isRecording)
            }

            HStack(spacing: 10) {
                Button(recorder.isRecording ? "Stop & Save Clip" : "Start Recording") {
                    if recorder.isRecording {
                        _ = recorder.stopAndSave()
                    } else {
                        appState.classifier.reset()
                        recorder.start(mirrorX: appState.tracker.mirrorX)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(recorder.isRecording ? .red : .accentColor)

                if recorder.isRecording {
                    Button("Discard") { recorder.cancel() }
                        .buttonStyle(.bordered)
                }

                Spacer()

                Button("Open Folder") { recorder.openRecordingsFolder() }
                    .buttonStyle(.bordered)

                Button("Delete All") { confirmDeleteRecordings = true }
                    .buttonStyle(.bordered)
                    .disabled(recorder.savedCounts.values.reduce(0, +) == 0)
            }

            // Per-label saved counts
            let totalSaved = recorder.savedCounts.values.reduce(0, +)
            HStack(spacing: 8) {
                Text("Saved (\(totalSaved)):")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(GestureLabel.allCases) { g in
                            let n = recorder.savedCounts[g] ?? 0
                            Text("\(g.shortName): \(n)")
                                .font(.system(size: 10, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(n > 0 ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06)))
                        }
                    }
                }
            }

            if let last = recorder.lastSavedFileName {
                Text("Last saved: \(last)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(recorder.isRecording ? Color.red.opacity(0.08) : Color.primary.opacity(0.04)))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(recorder.isRecording ? Color.red.opacity(0.5) : Color.primary.opacity(0.1), lineWidth: 1)
        )
        .alert("Delete all landmark recordings?", isPresented: $confirmDeleteRecordings) {
            Button("Delete All", role: .destructive) { recorder.deleteAllRecordings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all saved JSON landmark files from Application Support/Rocky/Recordings.")
        }
    }

    private func iconPose(for lesson: GestureLesson) -> HandPose {
        switch lesson {
        case .play: return .open
        case .pause: return .fist
        case .volume: return .pinch
        case .seek: return .pinch
        case .trackSkip: return .pointRight
        case .scroll: return .twoFinger
        }
    }

    private func handleEvent(_ ev: GestureEvent) {
        switch ev {
        case .play:
            if testAreaEnabled { playing = true }
            appendLog("PLAY")
        case .pause:
            if testAreaEnabled { playing = false }
            appendLog("PAUSE")
        case .pinchEngaged:
            appendLog("PINCH ENGAGED (axis undecided)")
        case .pinchAxisLockedVertical:
            appendLog("PINCH AXIS LOCKED: VERTICAL (volume)")
        case .pinchAxisLockedHorizontal:
            appendLog("PINCH AXIS LOCKED: HORIZONTAL (seek)")
        case .pinchReleased:
            appendLog("PINCH RELEASED -> NoPinch")
        case .seek(let dir):
            let s = settingsStore.settings.seekSeconds * (dir == .right ? 1 : -1)
            if testAreaEnabled { positionSec = max(0, min(180, positionSec + s)) }
            appendLog("SEEK \(dir == .right ? "RIGHT" : "LEFT") \(s > 0 ? "+\(s)s" : "\(s)s") (volEv=\(appState.pinchDebug.volumeEventsEmitted))")
        case .trackSkip(let dir):
            if testAreaEnabled { trackIdx = (trackIdx + (dir == .right ? 1 : tracks.count - 1)) % tracks.count }
            appendLog(dir == .right ? "NEXT TRACK" : "PREVIOUS TRACK")
        case .volumeChanged(let dy):
            if testAreaEnabled { volume = max(0, min(1, volume + dy * 1.6)) }
            appendLog(String(format: "VOLUME %+.0f%% (seekEv=%d)", dy * 160, appState.pinchDebug.seekStepsEmitted))
        case .volumeBegan:
            appendLog("VOLUME began")
        case .scrollChanged(let dy):
            if testAreaEnabled {
                let sign: CGFloat = settingsStore.settings.invertScroll ? 1 : -1
                scrollOffset = max(-55, min(55, scrollOffset + CGFloat(dy) * 240 * sign))
            }
        case .scrollBegan:
            appendLog("SCROLL two-finger began")
        case .notSure(let m):
            appendLog("NOT SURE: \(m.rawValue)")
        default:
            break
        }
    }

    private func appendLog(_ text: String) {
        let df = DateFormatter(); df.dateFormat = "HH:mm:ss"
        recentLog.insert("[\(df.string(from: Date()))] \(text)", at: 0)
        if recentLog.count > 12 { recentLog.removeLast() }
    }
}
