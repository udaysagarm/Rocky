import Foundation

public enum FingerState: String, Codable { case extended, between, curled }

/// The discrete hand shape for one frame.
public enum HandPose: String, Codable, CaseIterable {
    case open        // all four fingers extended
    case fist        // all four fingers curled
    case pinch       // thumb tip touching index tip, other fingers not a fist
    case twoFinger   // index + middle extended, ring + little curled, thumb away
    case pointLeft   // index extended, others curled, pointing to the user's left
    case pointRight  // ... to the user's right
    case pointOther  // index extended but pointing up/down (not a track-skip)
    case unknown

    public var label: String {
        switch self {
        case .open: return "Open hand"
        case .fist: return "Closed hand"
        case .pinch: return "Pinch"
        case .twoFinger: return "Two fingers"
        case .pointLeft: return "Point left"
        case .pointRight: return "Point right"
        case .pointOther: return "Pointing up"
        case .unknown: return "Hand"
        }
    }

    public var isPoint: Bool { self == .pointLeft || self == .pointRight }
}

/// Everything derived from one frame. Shown verbatim in the debug overlay.
public struct PoseFeatures {
    public var timestamp: Double
    public var scale: Double                    // image units
    public var fingerRatios: [Double]           // index, middle, ring, little
    public var fingerStates: [FingerState]      // index, middle, ring, little
    public var pinchDistance: Double            // scale units
    public var isPinching: Bool                 // with hysteresis
    public var indexDirection: Vec2             // unit vector MCP → tip (user perspective)
    public var center: Vec2                     // smoothed palm centre (image units)
    public var velocity: Vec2                   // image units / s
    public var pose: HandPose
    public var confidence: Double

    public var extendedCount: Int { fingerStates.filter { $0 == .extended }.count }
    public var curledCount: Int { fingerStates.filter { $0 == .curled }.count }
    /// Open-ish: used for swipes, where motion blur can make one finger read as "between".
    public var isOpenish: Bool { pose == .open || (extendedCount >= 3 && curledCount == 0) }
}

/// Converts raw frames into smoothed features. Stateful (smoothing, hysteresis, velocity history).
public final class FeatureExtractor {
    public var thresholds: GestureThresholds {
        didSet { personalClassifier?.thresholds = thresholds }
    }
    /// Optional Personal-mode kNN pose classifier (Phase 1). When nil, uses the Standard rule-based pose classifier unchanged.
    public var personalClassifier: PersonalPoseClassifier?
    public private(set) var lastPersonalMatch: PersonalPoseMatch?
    private var smoothed: [JointName: Vec2] = [:]
    private var fingerStates: [FingerState] = [.between, .between, .between, .between]
    private var pinching = false
    private var centerHistory: [(t: Double, c: Vec2)] = []

    public init(thresholds: GestureThresholds, personalClassifier: PersonalPoseClassifier? = nil) {
        self.thresholds = thresholds
        self.personalClassifier = personalClassifier
    }

    public func reset() {
        smoothed = [:]
        fingerStates = [.between, .between, .between, .between]
        pinching = false
        centerHistory = []
    }

    public func extract(_ frame: HandFrame) -> PoseFeatures? {
        guard frame.isComplete else { return nil }
        let t = thresholds

        // 1. Smooth joints (EMA). Large jumps (fast motion) are passed through with less lag
        //    so swipes are not smeared away.
        var hand = frame
        for (name, p) in frame.joints {
            if let prev = smoothed[name] {
                let jump = p.distance(to: prev)
                let alpha = jump > 0.05 ? max(t.jointSmoothing, 0.85) : t.jointSmoothing
                smoothed[name] = prev.lerp(to: p, alpha)
            } else {
                smoothed[name] = p
            }
        }
        hand.joints = smoothed.filter { frame.joints[$0.key] != nil }

        let scale = max(hand.scale, 1e-4)
        guard let wrist = hand[.wrist] else { return nil }

        // 2. Finger extension with hysteresis.
        let fingers: [(JointName, JointName)] = [(.indexMCP, .indexTip), (.middleMCP, .middleTip),
                                                 (.ringMCP, .ringTip), (.littleMCP, .littleTip)]
        var ratios: [Double] = []
        for (i, (mcpName, tipName)) in fingers.enumerated() {
            guard let mcp = hand[mcpName], let tip = hand[tipName] else { ratios.append(0); continue }
            let base = max(wrist.distance(to: mcp), 1e-4)
            let r = wrist.distance(to: tip) / base
            ratios.append(r)
            let prev = fingerStates[i]
            var next: FingerState
            switch prev {
            case .extended:
                next = r >= t.fingerExtendedExit ? .extended : (r < t.fingerCurledEnter ? .curled : .between)
            case .curled:
                next = r <= t.fingerCurledExit ? .curled : (r > t.fingerExtendedEnter ? .extended : .between)
            case .between:
                next = r > t.fingerExtendedEnter ? .extended : (r < t.fingerCurledEnter ? .curled : .between)
            }
            fingerStates[i] = next
        }

        // 3. Pinch distance with hysteresis.
        let thumbTip = hand[.thumbTip]!, indexTip = hand[.indexTip]!, indexMCP = hand[.indexMCP]!
        let pinchDist = thumbTip.distance(to: indexTip) / scale
        if pinching { pinching = pinchDist < t.pinchRelease } else { pinching = pinchDist < t.pinchEngage }

        // 4. Direction + centre + velocity.
        let dir = (indexTip - indexMCP).normalized
        let center = hand.center
        centerHistory.append((frame.timestamp, center))
        centerHistory.removeAll { frame.timestamp - $0.t > max(t.velocityWindow, t.swipeWindow) + 0.1 }
        var velocity = Vec2.zero
        if let ref = centerHistory.last(where: { frame.timestamp - $0.t >= t.velocityWindow }) ?? centerHistory.first,
           frame.timestamp - ref.t > 1e-3 {
            velocity = (center - ref.c) / (frame.timestamp - ref.t)
        }

        // 5. Pose — Personal kNN classifier when enrolled & active, else Standard rule-based classifier unchanged.
        let s = fingerStates
        let pose: HandPose
        if let personal = personalClassifier {
            let match = personal.classify(hand)
            lastPersonalMatch = match
            pose = match.pose
            if pose == .pinch {
                pinching = true
            } else if pose != .unknown {
                pinching = false
            }
        } else {
            lastPersonalMatch = nil
            let othersAllCurled = s[1] == .curled && s[2] == .curled && s[3] == .curled
            if s.allSatisfy({ $0 == .curled }) {
                pose = .fist
            } else if pinching && !othersAllCurled {
                // Thumb touches index and the other fingers are relaxed/extended (not a fist).
                pose = .pinch
            } else if (s[0] == .extended && s[1] == .extended && s[2] == .extended && s[3] != .curled) {
                pose = .open
            } else if s[0] == .extended && s[1] == .extended && s[2] != .extended && s[3] != .extended
                        && (s[2] == .curled || s[3] == .curled) && pinchDist > t.pinchRelease {
                pose = .twoFinger
            } else if s[0] == .extended && s[1] != .extended && s[2] != .extended && s[3] != .extended
                        && [s[1], s[2], s[3]].filter({ $0 == .curled }).count >= 2 {
                if abs(dir.x) >= t.pointMinHorizontal {
                    pose = dir.x > 0 ? .pointRight : .pointLeft
                } else {
                    pose = .pointOther
                }
            } else {
                pose = .unknown
            }
        }

        return PoseFeatures(timestamp: frame.timestamp, scale: scale, fingerRatios: ratios, fingerStates: s,
                            pinchDistance: pinchDist, isPinching: pinching, indexDirection: dir,
                            center: center, velocity: velocity, pose: pose, confidence: frame.confidence)
    }
}
