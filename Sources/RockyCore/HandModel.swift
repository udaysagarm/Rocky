import Foundation

/// Minimal 2D vector so the classifier never depends on CoreGraphics / Vision types.
public struct Vec2: Equatable, Codable, CustomStringConvertible {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public static let zero = Vec2(0, 0)
    public static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x + b.x, a.y + b.y) }
    public static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x - b.x, a.y - b.y) }
    public static func * (a: Vec2, s: Double) -> Vec2 { Vec2(a.x * s, a.y * s) }
    public static func / (a: Vec2, s: Double) -> Vec2 { Vec2(a.x / s, a.y / s) }
    public var length: Double { (x * x + y * y).squareRoot() }
    public var normalized: Vec2 { let l = length; return l > 1e-9 ? self / l : .zero }
    public func distance(to o: Vec2) -> Double { (self - o).length }
    public func rotated(by radians: Double) -> Vec2 {
        let c = cos(radians), s = sin(radians)
        return Vec2(x * c - y * s, x * s + y * c)
    }
    public func lerp(to o: Vec2, _ t: Double) -> Vec2 { self + (o - self) * t }
    public var description: String { String(format: "(%.3f, %.3f)", x, y) }
}

public enum JointName: String, CaseIterable, Codable {
    case wrist
    case thumbCMC, thumbMP, thumbIP, thumbTip
    case indexMCP, indexPIP, indexDIP, indexTip
    case middleMCP, middlePIP, middleDIP, middleTip
    case ringMCP, ringPIP, ringDIP, ringTip
    case littleMCP, littlePIP, littleDIP, littleTip
}

public enum Chirality: String, Codable { case left, right, unknown }

/// One hand observation for one frame.
///
/// Coordinate convention (important — mirrored coordinates are a classic bug source):
/// * Normalised image coordinates in 0...1.
/// * `x` increases towards the **user's right** (camera mirroring already corrected by the tracker).
/// * `y` increases **upwards**.
public struct HandFrame: Codable {
    public var timestamp: Double
    public var joints: [JointName: Vec2]
    /// Per-joint Vision confidence (0...1) when available. Empty for synthetic fixtures.
    public var jointConfidences: [JointName: Double]
    public var confidence: Double
    public var chirality: Chirality

    public init(
        timestamp: Double,
        joints: [JointName: Vec2],
        jointConfidences: [JointName: Double] = [:],
        confidence: Double = 1,
        chirality: Chirality = .unknown
    ) {
        self.timestamp = timestamp
        self.joints = joints
        self.jointConfidences = jointConfidences
        self.confidence = confidence
        self.chirality = chirality
    }

    public subscript(_ j: JointName) -> Vec2? { joints[j] }

    /// Has every joint the classifier needs.
    public var isComplete: Bool {
        let required: [JointName] = [.wrist, .thumbTip, .indexMCP, .indexPIP, .indexTip, .middleMCP, .middleTip,
                                     .ringMCP, .ringTip, .littleMCP, .littleTip]
        return required.allSatisfy { joints[$0] != nil }
    }

    /// Wrist → middle-finger base distance; the hand-size reference used to normalise thresholds.
    public var scale: Double {
        guard let w = joints[.wrist], let m = joints[.middleMCP] else { return 0 }
        return w.distance(to: m)
    }

    /// Palm centre: mean of wrist and the four finger bases.
    public var center: Vec2 {
        let pts: [JointName] = [.wrist, .indexMCP, .middleMCP, .ringMCP, .littleMCP]
        let found = pts.compactMap { joints[$0] }
        guard !found.isEmpty else { return .zero }
        return found.reduce(.zero, +) / Double(found.count)
    }
}
