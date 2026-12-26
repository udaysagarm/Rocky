import Foundation

/// Normalises hand landmarks identically for enrollment and live inference (Phase 1):
/// 1. Mirroring already corrected by tracker (+x = user's right).
/// 2. Translate to wrist origin.
/// 3. Scale by wrist → middle-MCP distance (`hand.scale`).
/// 4. Canonicalise left/right handedness for palm geometry (flip local x for `.left` hands)
///    while preserving explicit user-perspective pointing direction (`indexDirection.x`) so
///    point-left and point-right are never confused.
public enum LandmarkNormalizer {

    /// Canonical joint ordering (20 non-wrist joints).
    public static let orderedJoints: [JointName] = [
        .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
        .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip,
        .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip,
    ]

    /// Produces a fixed-length (47-element) normalised feature vector for kNN pose classification:
    /// - 20 × 2 wrist-relative, scale-normalised, handedness-canonicalised joint coordinates (40)
    /// - 4 finger extension ratios (wrist→tip / wrist→MCP) (4)
    /// - 1 thumb-to-index tip distance in scale units (1)
    /// - 2 user-perspective index pointing direction components (dx, dy) (2, weighted for pointL/R separation)
    public static func poseFeatureVector(from hand: HandFrame) -> [Double]? {
        guard hand.isComplete, let wrist = hand[.wrist] else { return nil }
        let scale = max(hand.scale, 1e-4)
        let flipX: Double = (hand.chirality == .left) ? -1.0 : 1.0

        var v: [Double] = []
        v.reserveCapacity(47)

        // 20 joints × (x, y) in wrist-origin, scale-normalised, canonical-handedness frame
        for j in orderedJoints {
            if let p = hand[j] {
                let rel = (p - wrist) / scale
                v.append(rel.x * flipX)
                v.append(rel.y)
            } else {
                v.append(0)
                v.append(0)
            }
        }

        // 4 finger extension ratios (weighted 1.5x so finger curl dominates palm tilt)
        let fingers: [(JointName, JointName)] = [
            (.indexMCP, .indexTip), (.middleMCP, .middleTip),
            (.ringMCP, .ringTip), (.littleMCP, .littleTip),
        ]
        for (mcpName, tipName) in fingers {
            if let mcp = hand[mcpName], let tip = hand[tipName] {
                let base = max(wrist.distance(to: mcp), 1e-4)
                v.append((wrist.distance(to: tip) / base) * 1.5)
            } else {
                v.append(0)
            }
        }

        // Thumb-to-index distance (weighted 2.0x to separate pinch from fist & two-finger scroll)
        let pinchDist = (hand[.thumbTip]!.distance(to: hand[.indexTip]!) / scale)
        v.append(pinchDist * 2.0)

        // User-perspective index direction (NOT handedness-flipped, weighted 1.8x for pointLeft vs pointRight)
        let dir = (hand[.indexTip]! - hand[.indexMCP]!).normalized
        v.append(dir.x * 1.8)
        v.append(dir.y * 1.8)

        return v
    }

    public static func euclideanDistance(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count else { return .infinity }
        var sum = 0.0
        for i in 0..<a.count {
            let d = a[i] - b[i]
            sum += d * d
        }
        return sum.squareRoot()
    }
}

/// Guided variation prompts shown during personal enrollment (spec Phase 1).
public enum EnrollmentVariation: String, Codable, CaseIterable {
    case normal = "Normal distance"
    case closer = "A little closer"
    case farther = "A little farther"
    case tiltLeft = "Tilted slightly left"
    case tiltRight = "Tilted slightly right"
    case natural = "Move naturally — don't make a gesture"
}

/// One quality-gated sample captured during personal enrollment.
/// Stores hand-landmark sequences and normalised feature vectors ONLY — never images or video.
public struct EnrollmentSample: Codable, Identifiable {
    public var id: String
    public var label: GestureLabel
    /// Pose prototype class learned from this sample (`.unknown` represents the explicit "none" class).
    public var poseClass: HandPose
    public var variation: EnrollmentVariation
    public var recordedAt: String
    public var featureVector: [Double]
    /// Full landmark sequence for Phase 2 temporal classification.
    public var frames: [RecordedFrame]

    public init(
        id: String = UUID().uuidString,
        label: GestureLabel,
        poseClass: HandPose,
        variation: EnrollmentVariation,
        recordedAt: String = ISO8601DateFormatter().string(from: Date()),
        featureVector: [Double],
        frames: [RecordedFrame]
    ) {
        self.id = id
        self.label = label
        self.poseClass = poseClass
        self.variation = variation
        self.recordedAt = recordedAt
        self.featureVector = featureVector
        self.frames = frames
    }
}

/// Persisted local personal enrollment profile (`~/Library/Application Support/Rocky/enrollment.json`).
/// Documented format v1: landmark sequences and derived feature vectors only; zero images or video.
public struct EnrollmentProfile: Codable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var createdAt: String
    public var updatedAt: String
    public var mirrorX: Bool
    public var samples: [EnrollmentSample]

    public init(
        createdAt: String = ISO8601DateFormatter().string(from: Date()),
        updatedAt: String = ISO8601DateFormatter().string(from: Date()),
        mirrorX: Bool = true,
        samples: [EnrollmentSample] = []
    ) {
        self.formatVersion = Self.currentFormatVersion
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.mirrorX = mirrorX
        self.samples = samples
    }

    public var sampleCountsByLabel: [GestureLabel: Int] {
        var out: [GestureLabel: Int] = [:]
        for g in GestureLabel.allCases { out[g] = 0 }
        for s in samples { out[s.label, default: 0] += 1 }
        return out
    }

    public var isUsable: Bool {
        // Need at least some gesture samples and some negative/none samples for safe Personal mode.
        let nonNone = samples.filter { $0.poseClass != .unknown }.count
        return nonNone >= 6
    }
}

/// Quality gate for enrollment samples (spec Phase 1 step 4).
public enum EnrollmentQualityResult: Equatable {
    case accepted
    case rejected(reason: String)
}

public enum EnrollmentQualityGate {
    public static func validate(
        hand: HandFrame?,
        brightness: Double,
        thresholds: GestureThresholds
    ) -> EnrollmentQualityResult {
        if brightness < thresholds.darkLuma {
            return .rejected(reason: "Too dark — add a bit more light so your hand is clear.")
        }
        guard let hand else {
            return .rejected(reason: "No hand visible — hold your hand up facing the camera.")
        }
        if hand[.thumbTip] == nil || (hand.jointConfidences[.thumbTip] ?? hand.confidence) < thresholds.minJointConfidence {
            return .rejected(reason: "Your thumb was hidden — turn your palm slightly toward the camera.")
        }
        guard hand.isComplete else {
            return .rejected(reason: "Keep all five fingers inside the frame.")
        }
        if hand.confidence < thresholds.enrollmentMinConfidence {
            return .rejected(reason: "Hand tracking was blurry — hold steady for a moment.")
        }
        let scale = hand.scale
        if scale < thresholds.handTooFarScale {
            return .rejected(reason: "Too far — move a little closer to the camera.")
        }
        if scale > thresholds.handTooCloseScale {
            return .rejected(reason: "Too close — move back a little.")
        }
        let c = hand.center
        let m = thresholds.edgeMargin
        if c.x < m || c.x > 1 - m || c.y < m || c.y > 1 - m {
            return .rejected(reason: "Move your hand toward the middle of the frame.")
        }
        return .accepted
    }
}

/// k-Nearest-Neighbours pose classifier over personally enrolled landmark features (Phase 1).
/// Enforces a distance threshold and a top-2 class margin; the `.unknown` ("none") class can win.
public struct PersonalPoseMatch: Equatable {
    public var pose: HandPose
    public var bestDistance: Double
    public var margin: Double
    public var rejectedReason: String?
}

public final class PersonalPoseClassifier {
    public private(set) var profile: EnrollmentProfile
    public var thresholds: GestureThresholds

    private let prototypes: [(pose: HandPose, vec: [Double])]

    public init(profile: EnrollmentProfile, thresholds: GestureThresholds = .default) {
        self.profile = profile
        self.thresholds = thresholds
        self.prototypes = profile.samples.map { ($0.poseClass, $0.featureVector) }
    }

    public func classify(_ hand: HandFrame) -> PersonalPoseMatch {
        guard !prototypes.isEmpty, let query = LandmarkNormalizer.poseFeatureVector(from: hand) else {
            return PersonalPoseMatch(pose: .unknown, bestDistance: .infinity, margin: 0, rejectedReason: "incomplete hand")
        }

        // Compute distances to all prototypes
        var dists: [(pose: HandPose, d: Double)] = []
        dists.reserveCapacity(prototypes.count)
        for p in prototypes {
            let d = LandmarkNormalizer.euclideanDistance(query, p.vec)
            dists.append((p.pose, d))
        }
        dists.sort { $0.d < $1.d }

        let k = max(1, min(thresholds.knnK, dists.count))
        let neighbors = dists.prefix(k)

        // Inverse-distance weighted vote per class (`.unknown` = explicit "none" class competes equally!)
        var classWeights: [HandPose: Double] = [:]
        var classMinDist: [HandPose: Double] = [:]
        for n in neighbors {
            let w = 1.0 / (n.d + 0.05)
            classWeights[n.pose, default: 0] += w
            classMinDist[n.pose] = min(classMinDist[n.pose] ?? .infinity, n.d)
        }

        let ranked = classWeights.sorted { $0.value > $1.value }
        guard let best = ranked.first else {
            return PersonalPoseMatch(pose: .unknown, bestDistance: .infinity, margin: 0, rejectedReason: "no neighbors")
        }

        let bestDist = classMinDist[best.key] ?? .infinity
        let secondWeight = ranked.count > 1 ? ranked[1].value : 0.0
        let margin = best.value > 0 ? (best.value - secondWeight) / best.value : 0.0

        // 1. Distance rejection: too far from any enrolled pose -> none / not sure
        if bestDist > thresholds.knnMaxDistance {
            return PersonalPoseMatch(pose: .unknown, bestDistance: bestDist, margin: margin, rejectedReason: "too far (\(String(format: "%.2f", bestDist)))")
        }

        // 2. Explicit "none" class won -> reject cleanly
        if best.key == .unknown {
            return PersonalPoseMatch(pose: .unknown, bestDistance: bestDist, margin: margin, rejectedReason: "matched none class")
        }

        // 3. Low-margin rejection: top two classes are too close -> none / not sure
        if ranked.count > 1 && margin < thresholds.knnMinMargin {
            return PersonalPoseMatch(pose: .unknown, bestDistance: bestDist, margin: margin, rejectedReason: "low margin (\(String(format: "%.2f", margin)))")
        }

        return PersonalPoseMatch(pose: best.key, bestDistance: bestDist, margin: margin, rejectedReason: nil)
    }
}
