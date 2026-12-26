import Foundation

/// Generates idealised hand joints for each pose. Used for classifier tests (fixtures) and for
/// sanity-checking thresholds. Coordinates follow the `HandFrame` convention (x = user's right, y up).
public enum SyntheticHand {

    /// Local hand coordinates: wrist at origin, fingers pointing up, scale 1 = wrist→middle MCP.
    /// Right hand as the user sees it (thumb on the left).
    static func local(_ pose: HandPose) -> [JointName: Vec2] {
        var j: [JointName: Vec2] = [.wrist: Vec2(0, 0)]
        let mcps: [(JointName, JointName, JointName, JointName, Double, Double)] = [
            (.indexMCP, .indexPIP, .indexDIP, .indexTip, -0.30, 0.90),
            (.middleMCP, .middlePIP, .middleDIP, .middleTip, -0.08, 1.00),
            (.ringMCP, .ringPIP, .ringDIP, .ringTip, 0.14, 0.95),
            (.littleMCP, .littlePIP, .littleDIP, .littleTip, 0.33, 0.75),
        ]
        func mcpY(_ x: Double) -> Double { (1.0 - x * x).squareRoot() * (x > 0.25 ? 0.88 : 1.0) }

        func finger(_ i: Int, extended: Bool) {
            let (m, p, d, tip, x, len) = mcps[i]
            let base = Vec2(x, mcpY(x))
            j[m] = base
            if extended {
                j[p] = base + Vec2(0, len * 0.45)
                j[d] = base + Vec2(0, len * 0.75)
                j[tip] = base + Vec2(0, len)
            } else {
                j[p] = base + Vec2(0, 0.22)
                j[d] = base + Vec2(0, 0.05)
                j[tip] = base + Vec2(0, -0.18)
            }
        }

        j[.thumbCMC] = Vec2(-0.30, 0.25)
        let ext: [Bool]
        switch pose {
        case .open: ext = [true, true, true, true]
        case .fist: ext = [false, false, false, false]
        case .twoFinger: ext = [true, true, false, false]
        case .pointLeft, .pointRight, .pointOther: ext = [true, false, false, false]
        case .pinch: ext = [true, true, true, true]
        case .unknown: ext = [true, false, true, false]
        }
        for i in 0..<4 { finger(i, extended: ext[i]) }

        switch pose {
        case .open:
            j[.thumbMP] = Vec2(-0.55, 0.45); j[.thumbIP] = Vec2(-0.72, 0.62); j[.thumbTip] = Vec2(-0.85, 0.78)
        case .pinch:
            // Index curves towards the thumb; tips touch.
            let base = j[.indexMCP]!
            j[.indexPIP] = base + Vec2(-0.08, 0.35)
            j[.indexDIP] = base + Vec2(-0.16, 0.50)
            j[.indexTip] = base + Vec2(-0.18, 0.40)
            j[.thumbMP] = Vec2(-0.50, 0.45); j[.thumbIP] = Vec2(-0.52, 0.70)
            j[.thumbTip] = j[.indexTip]! + Vec2(-0.03, -0.04)
        default:
            // Thumb tucked across the curled fingers.
            j[.thumbMP] = Vec2(-0.35, 0.45); j[.thumbIP] = Vec2(-0.15, 0.55); j[.thumbTip] = Vec2(0.08, 0.55)
        }
        return j
    }

    /// World-space joints for a pose, positioned so the palm centre is at `center`.
    /// `scale` is wrist→middle-MCP distance in image units.
    public static func joints(_ pose: HandPose, center: Vec2, scale: Double = 0.12) -> [JointName: Vec2] {
        var l = local(pose)
        let rotation: Double
        switch pose {
        case .pointRight: rotation = -Double.pi / 2
        case .pointLeft: rotation = Double.pi / 2
        default: rotation = 0
        }
        if rotation != 0 { l = l.mapValues { $0.rotated(by: rotation) } }
        let palm: [JointName] = [.wrist, .indexMCP, .middleMCP, .ringMCP, .littleMCP]
        let c = palm.compactMap { l[$0] }.reduce(.zero, +) / Double(palm.count)
        return l.mapValues { center + ($0 - c) * scale }
    }

    public static func frame(_ pose: HandPose, center: Vec2, scale: Double = 0.12, t: Double) -> HandFrame {
        HandFrame(timestamp: t, joints: joints(pose, center: center, scale: scale), confidence: 0.9, chirality: .right)
    }

    /// Linear blend between two poses (for transitions).
    public static func blend(_ a: HandPose, _ b: HandPose, _ k: Double, center: Vec2, scale: Double = 0.12, t: Double) -> HandFrame {
        let ja = joints(a, center: center, scale: scale), jb = joints(b, center: center, scale: scale)
        var out: [JointName: Vec2] = [:]
        for (n, p) in ja { if let q = jb[n] { out[n] = p.lerp(to: q, k) } }
        return HandFrame(timestamp: t, joints: out, confidence: 0.9, chirality: .right)
    }
}
