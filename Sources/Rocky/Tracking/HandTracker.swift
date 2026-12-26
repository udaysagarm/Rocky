import Foundation
import Vision
import CoreMedia
import CoreVideo
import RockyCore

/// Per-frame tracking quality used for the hand-position check and overlay hints.
enum TrackingQuality: String {
    case noHand, ok, tooFar, tooClose, partlyOut, tooDark

    var message: String {
        switch self {
        case .noHand: return "Show your hand"
        case .ok: return "Looking good — hand tracked"
        case .tooFar: return "Move a little closer"
        case .tooClose: return "Move back a little"
        case .partlyOut: return "Move your hand to the middle of the view"
        case .tooDark: return "Too dark to see your hand"
        }
    }
}

struct TrackerOutput {
    var hand: HandFrame?          // selected hand, user-perspective coordinates
    var otherHands: Int
    var brightness: Double        // mean luma 0...1
    var quality: TrackingQuality
    var timestamp: Double
}

/// Vision hand-pose detection, joint extraction, mirroring correction, hand selection and quality.
/// Runs on the camera frame queue.
final class HandTracker {
    private let request: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        return r
    }()
    private let sequence = VNSequenceRequestHandler()
    var preferredHand: HandPreference = .either
    var thresholds: GestureThresholds = .default
    /// The raw buffer from the front camera is un-mirrored, so the user's right hand appears on
    /// the image's left. Flipping x gives user-perspective coordinates. Verify with a real camera:
    /// pointing to YOUR right must read as "Point right" in Practice Mode's debug view.
    var mirrorX = true
    private var lastCenter: Vec2?
    private var darkFrames = 0

    private static let jointMap: [(VNHumanHandPoseObservation.JointName, JointName)] = [
        (.wrist, .wrist),
        (.thumbCMC, .thumbCMC), (.thumbMP, .thumbMP), (.thumbIP, .thumbIP), (.thumbTip, .thumbTip),
        (.indexMCP, .indexMCP), (.indexPIP, .indexPIP), (.indexDIP, .indexDIP), (.indexTip, .indexTip),
        (.middleMCP, .middleMCP), (.middlePIP, .middlePIP), (.middleDIP, .middleDIP), (.middleTip, .middleTip),
        (.ringMCP, .ringMCP), (.ringPIP, .ringPIP), (.ringDIP, .ringDIP), (.ringTip, .ringTip),
        (.littleMCP, .littleMCP), (.littlePIP, .littlePIP), (.littleDIP, .littleDIP), (.littleTip, .littleTip),
    ]

    func reset() { lastCenter = nil; darkFrames = 0 }

    func process(_ sample: CMSampleBuffer) -> TrackerOutput? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { return nil }
        let ts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        let brightness = Self.meanLuma(pixelBuffer)

        do {
            try sequence.perform([request], on: pixelBuffer, orientation: .up)
        } catch {
            return TrackerOutput(hand: nil, otherHands: 0, brightness: brightness, quality: .noHand, timestamp: ts)
        }
        let observations = request.results ?? []
        var hands: [HandFrame] = []
        for obs in observations {
            guard let points = try? obs.recognizedPoints(.all) else { continue }
            var joints: [JointName: Vec2] = [:]
            var jointConfidences: [JointName: Double] = [:]
            var confSum = 0.0
            for (vn, name) in Self.jointMap {
                guard let p = points[vn] else { continue }
                let c = Double(p.confidence)
                jointConfidences[name] = c
                guard c >= thresholds.minJointConfidence else { continue }
                let x = mirrorX ? 1 - Double(p.location.x) : Double(p.location.x)
                joints[name] = Vec2(x, Double(p.location.y))
                confSum += c
            }
            guard joints.count >= 8 else { continue }
            let chir: RockyCore.Chirality
            switch obs.chirality {
            case .left: chir = .left
            case .right: chir = .right
            default: chir = .unknown
            }
            hands.append(HandFrame(
                timestamp: ts,
                joints: joints,
                jointConfidences: jointConfidences,
                confidence: confSum / Double(joints.count),
                chirality: chir
            ))
        }

        let selected = select(hands)
        lastCenter = selected?.center
        if brightness < thresholds.darkLuma { darkFrames += 1 } else { darkFrames = 0 }
        let quality = assess(selected, dark: darkFrames > 10)
        return TrackerOutput(hand: selected, otherHands: max(0, hands.count - 1), brightness: brightness, quality: quality, timestamp: ts)
    }

    /// Pick the preferred hand; never switch hands mid-gesture (stick to the hand nearest the last one).
    private func select(_ hands: [HandFrame]) -> HandFrame? {
        guard !hands.isEmpty else { return nil }
        if hands.count == 1 {
            let h = hands[0]
            if let pref = chirality(for: preferredHand), h.chirality != .unknown, h.chirality != pref, lastCenter == nil { return nil }
            return h
        }
        if let last = lastCenter {
            return hands.min { $0.center.distance(to: last) < $1.center.distance(to: last) }
        }
        if let pref = chirality(for: preferredHand), let h = hands.first(where: { $0.chirality == pref }) { return h }
        return hands.max { $0.scale < $1.scale }   // the nearest/largest hand
    }

    private func chirality(for p: HandPreference) -> RockyCore.Chirality? {
        switch p { case .either: return nil; case .left: return .left; case .right: return .right }
    }

    private func assess(_ hand: HandFrame?, dark: Bool) -> TrackingQuality {
        guard let hand else { return dark ? .tooDark : .noHand }
        if !hand.isComplete { return .partlyOut }
        let s = hand.scale
        if s < thresholds.handTooFarScale { return .tooFar }
        if s > thresholds.handTooCloseScale { return .tooClose }
        let c = hand.center, m = thresholds.edgeMargin
        if c.x < m || c.x > 1 - m || c.y < m || c.y > 1 - m { return .partlyOut }
        return .ok
    }

    /// Sparse mean of the luma plane (cheap: ~1/256 of pixels).
    static func meanLuma(_ pb: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferGetPlaneCount(pb) > 0, let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return 0.5 }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0, n = 0
        var y = 0
        while y < h {
            var x = 0
            while x < w { sum += Int(ptr[y * stride + x]); n += 1; x += 16 }
            y += 16
        }
        return n > 0 ? Double(sum) / Double(n) / 255.0 : 0.5
    }
}
