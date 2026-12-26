import Foundation

/// Ground-truth label for a recorded landmark sequence (fixed v1 gesture map + negative/none).
public enum GestureLabel: String, Codable, CaseIterable, Identifiable {
    case play
    case pause
    case volume
    case swipeLeft
    case swipeRight
    case pointLeft
    case pointRight
    case scroll
    case none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .play: return "Play (closed → open)"
        case .pause: return "Pause (open → closed)"
        case .volume: return "Volume (pinch + move)"
        case .swipeLeft: return "Pinch Left (rewind)"
        case .swipeRight: return "Pinch Right (fast-forward)"
        case .pointLeft: return "Point Left (previous track)"
        case .pointRight: return "Point Right (next track)"
        case .scroll: return "Scroll (two fingers)"
        case .none: return "None / Negative"
        }
    }

    public var shortName: String {
        switch self {
        case .play: return "play"
        case .pause: return "pause"
        case .volume: return "volume"
        case .swipeLeft: return "seekL"
        case .swipeRight: return "seekR"
        case .pointLeft: return "pointL"
        case .pointRight: return "pointR"
        case .scroll: return "scroll"
        case .none: return "none"
        }
    }

    public var isDiscrete: Bool {
        switch self {
        case .play, .pause, .swipeLeft, .swipeRight, .pointLeft, .pointRight: return true
        default: return false
        }
    }

    public var isContinuous: Bool {
        self == .volume || self == .scroll
    }

    public var isNegative: Bool {
        self == .none
    }
}

/// Serializable form of `GestureEvent` stored alongside recorded frames.
public struct RecordedEvent: Codable, Equatable {
    public var kind: String
    public var detail: String?
    public var value: Double?

    public init(kind: String, detail: String? = nil, value: Double? = nil) {
        self.kind = kind
        self.detail = detail
        self.value = value
    }

    public init(from event: GestureEvent) {
        switch event {
        case .handFound: self.init(kind: "handFound")
        case .handLost: self.init(kind: "handLost")
        case .poseChanged(let p): self.init(kind: "poseChanged", detail: p.rawValue)
        case .play: self.init(kind: "play")
        case .pause: self.init(kind: "pause")
        case .seek(let d): self.init(kind: "seek", detail: d.rawValue)
        case .trackSkip(let d): self.init(kind: "trackSkip", detail: d.rawValue)
        case .holdProgress(let d, let p): self.init(kind: "holdProgress", detail: d.rawValue, value: p)
        case .holdCancelled: self.init(kind: "holdCancelled")
        case .pinchEngaged: self.init(kind: "pinchEngaged")
        case .pinchAxisLockedVertical: self.init(kind: "pinchAxisLockedVertical")
        case .pinchAxisLockedHorizontal: self.init(kind: "pinchAxisLockedHorizontal")
        case .pinchReleased: self.init(kind: "pinchReleased")
        case .volumeBegan: self.init(kind: "volumeBegan")
        case .volumeChanged(let dy): self.init(kind: "volumeChanged", value: dy)
        case .volumeEnded: self.init(kind: "volumeEnded")
        case .scrollBegan: self.init(kind: "scrollBegan")
        case .scrollChanged(let dy): self.init(kind: "scrollChanged", value: dy)
        case .scrollEnded: self.init(kind: "scrollEnded")
        case .notSure(let m): self.init(kind: "notSure", detail: m.rawValue)
        }
    }
}

/// One timestamped frame of hand-landmark telemetry. Never contains camera pixels or images.
public struct RecordedFrame: Codable {
    public var timestamp: Double
    public var joints: [JointName: Vec2]
    public var jointConfidences: [JointName: Double]
    public var overallConfidence: Double
    public var handScale: Double
    public var chirality: Chirality
    public var brightness: Double
    public var classifierState: ClassifierState
    public var emittedEvents: [RecordedEvent]

    public init(
        timestamp: Double,
        joints: [JointName: Vec2],
        jointConfidences: [JointName: Double],
        overallConfidence: Double,
        handScale: Double,
        chirality: Chirality,
        brightness: Double,
        classifierState: ClassifierState,
        emittedEvents: [RecordedEvent]
    ) {
        self.timestamp = timestamp
        self.joints = joints
        self.jointConfidences = jointConfidences
        self.overallConfidence = overallConfidence
        self.handScale = handScale
        self.chirality = chirality
        self.brightness = brightness
        self.classifierState = classifierState
        self.emittedEvents = emittedEvents
    }

    /// Reconstructs the `HandFrame` for offline replay (returns `nil` when no hand was present).
    public func asHandFrame() -> HandFrame? {
        guard !joints.isEmpty else { return nil }
        return HandFrame(
            timestamp: timestamp,
            joints: joints,
            jointConfidences: jointConfidences,
            confidence: overallConfidence,
            chirality: chirality
        )
    }
}

/// A labelled landmark sequence saved locally as JSON for offline replay evaluation and calibration.
/// Documented format (v1): landmarks, per-joint confidences, scale, handedness, classifier state,
/// and emitted events only — never camera images or video.
public struct LandmarkRecording: Codable, Identifiable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var id: String
    public var recordedAt: String
    public var sessionId: String
    public var label: GestureLabel
    public var notes: String
    public var mirrorX: Bool
    public var durationSeconds: Double
    public var frames: [RecordedFrame]

    public init(
        id: String = UUID().uuidString,
        recordedAt: String = ISO8601DateFormatter().string(from: Date()),
        sessionId: String,
        label: GestureLabel,
        notes: String = "",
        mirrorX: Bool = true,
        frames: [RecordedFrame]
    ) {
        self.formatVersion = Self.currentFormatVersion
        self.id = id
        self.recordedAt = recordedAt
        self.sessionId = sessionId
        self.label = label
        self.notes = notes
        self.mirrorX = mirrorX
        if let first = frames.first?.timestamp, let last = frames.last?.timestamp {
            self.durationSeconds = max(0, last - first)
        } else {
            self.durationSeconds = 0
        }
        self.frames = frames
    }
}
