import Foundation
import AppKit
import RockyCore

/// Records timestamped hand-landmark sequences locally for offline replay evaluation (Phase 0).
/// Stores landmark coordinates, per-joint confidences, scale, handedness, classifier state, and
/// emitted events ONLY — never camera images or video.
@MainActor
final class LandmarkRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    @Published var selectedLabel: GestureLabel = .play
    @Published var sessionId: String
    @Published var notes: String = ""
    @Published private(set) var recordedFrameCount: Int = 0
    @Published private(set) var recordedDuration: Double = 0
    @Published private(set) var savedCounts: [GestureLabel: Int] = [:]
    @Published private(set) var lastSavedFileName: String?

    private var frames: [RecordedFrame] = []
    private var startTimestamp: Double?
    private var mirrorX: Bool = true

    static var recordingsDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent(Brand.name, isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    init() {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        self.sessionId = "\(df.string(from: Date()))-s1"
        refreshSavedCounts()
    }

    func start(mirrorX: Bool) {
        guard !isRecording else { return }
        self.mirrorX = mirrorX
        frames = []
        startTimestamp = nil
        recordedFrameCount = 0
        recordedDuration = 0
        isRecording = true
        Diagnostics.shared.log("recorder", "started label=\(selectedLabel.rawValue) session=\(sessionId)")
    }

    func recordFrame(
        output: TrackerOutput,
        classifierState: ClassifierState,
        events: [GestureEvent]
    ) {
        guard isRecording else { return }
        if startTimestamp == nil { startTimestamp = output.timestamp }
        let relTime = max(0, output.timestamp - (startTimestamp ?? output.timestamp))
        let hand = output.hand
        let rf = RecordedFrame(
            timestamp: relTime,
            joints: hand?.joints ?? [:],
            jointConfidences: hand?.jointConfidences ?? [:],
            overallConfidence: hand?.confidence ?? 0,
            handScale: hand?.scale ?? 0,
            chirality: hand?.chirality ?? .unknown,
            brightness: output.brightness,
            classifierState: classifierState,
            emittedEvents: events.map { RecordedEvent(from: $0) }
        )
        frames.append(rf)
        recordedFrameCount = frames.count
        recordedDuration = relTime
    }

    @discardableResult
    func stopAndSave() -> URL? {
        guard isRecording else { return nil }
        isRecording = false
        guard !frames.isEmpty else {
            Diagnostics.shared.log("recorder", "stopped with 0 frames — nothing saved")
            return nil
        }

        let recording = LandmarkRecording(
            sessionId: sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "default" : sessionId.trimmingCharacters(in: .whitespacesAndNewlines),
            label: selectedLabel,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            mirrorX: mirrorX,
            frames: frames
        )

        let dir = Self.recordingsDirectory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let stamp = Self.fileTimestamp()
            let safeSession = recording.sessionId.replacingOccurrences(of: "/", with: "-")
            let fileName = "\(stamp)_\(safeSession)_\(recording.label.rawValue)_\(recording.id.prefix(6)).json"
            let url = dir.appendingPathComponent(fileName)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(recording)
            try data.write(to: url, options: .atomic)
            lastSavedFileName = fileName
            Diagnostics.shared.log("recorder", "saved \(fileName) (\(frames.count) frames, \(String(format: "%.1fs", recording.durationSeconds)))")
            frames = []
            refreshSavedCounts()
            return url
        } catch {
            Diagnostics.shared.log("recorder", "save failed: \(error.localizedDescription)")
            frames = []
            return nil
        }
    }

    func cancel() {
        isRecording = false
        frames = []
        recordedFrameCount = 0
        recordedDuration = 0
    }

    func refreshSavedCounts() {
        var counts: [GestureLabel: Int] = [:]
        for g in GestureLabel.allCases { counts[g] = 0 }
        let dir = Self.recordingsDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            let dec = JSONDecoder()
            for url in files where url.pathExtension == "json" {
                if let data = try? Data(contentsOf: url),
                   let rec = try? dec.decode(LandmarkRecording.self, from: data) {
                    counts[rec.label, default: 0] += 1
                }
            }
        }
        savedCounts = counts
    }

    func openRecordingsFolder() {
        let dir = Self.recordingsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    func deleteAllRecordings() {
        cancel()
        let dir = Self.recordingsDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for url in files where url.pathExtension == "json" {
                try? FileManager.default.removeItem(at: url)
            }
        }
        lastSavedFileName = nil
        refreshSavedCounts()
        Diagnostics.shared.log("recorder", "deleted all local landmark recordings")
    }

    private static func fileTimestamp() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        return df.string(from: Date())
    }
}
