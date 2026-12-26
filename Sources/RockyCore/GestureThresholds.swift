import Foundation

/// EVERY recognition threshold lives here. Values are starting points for calibration with a
/// real hand in front of a real camera (spec §9) — tune them with Practice Mode's debug overlay,
/// which shows the live value of each measured quantity next to its threshold.
///
/// Units:
/// * "scale"  = hand-size units (wrist → middle-finger base distance), so values are distance-independent.
/// * "image"  = fraction of image width/height (0...1).
public struct GestureThresholds: Codable, Equatable {

    // MARK: Smoothing

    /// EMA weight of the newest joint sample (0...1). Higher = more responsive, more jitter.
    /// Raise if swipes feel "smeared"/late; lower if finger states flicker on a still hand.
    public var jointSmoothing: Double = 0.6

    /// Seconds of centre history used to compute hand velocity.
    /// Raise if velocity readings are noisy; lower if swipes are detected late.
    public var velocityWindow: Double = 0.08

    // MARK: Finger extension (ratio = |wrist→tip| / |wrist→MCP|, per finger)

    /// Ratio above which a finger becomes "extended". Lower if straight fingers read as "between".
    public var fingerExtendedEnter: Double = 1.50
    /// Extended finger stays extended until ratio drops below this (hysteresis).
    public var fingerExtendedExit: Double = 1.38
    /// Ratio below which a finger becomes "curled". Raise if a fist is not recognised.
    public var fingerCurledEnter: Double = 1.15
    /// Curled finger stays curled until ratio rises above this (hysteresis).
    public var fingerCurledExit: Double = 1.28

    // MARK: Thumb / pinch grab & axis-lock (Volume vertical / Seek horizontal)

    /// Pinch engages when thumb-tip ↔ index-tip distance (in hand-scale units) drops below this.
    /// Raise if pinches are missed; lower if near-touches trigger a grab.
    public var pinchEngage: Double = 0.30
    /// Pinch releases when thumb-tip ↔ index-tip distance rises above this (hysteresis).
    /// Raise if volume or seek drops out mid-adjustment.
    public var pinchRelease: Double = 0.45
    /// A "near miss" pinch (for the "thumb needs to touch your index finger" hint) is below this.
    public var pinchNearMiss: Double = 0.60
    /// Consecutive frames the pinch pose must remain stable before entering PinchEngaged.
    public var pinchStabilityFrames: Int = 5
    /// Movement radius from the pinch anchor (in hand-scale units) ignored before deciding axis lock.
    /// Raise if tiny hand tremors lock an axis too early; lower if grab feels sluggish.
    public var pinchDeadZoneScale: Double = 0.25
    /// Axis dominance ratio: |dx| must be ≥ ratio * |dy| for horizontal seek lock,
    /// or |dy| ≥ ratio * |dx| for vertical volume lock. Diagonal movement inside this band stays undecided.
    public var pinchAxisDominanceRatio: Double = 1.4
    /// Horizontal travel (in hand-scale units) required while locked horizontal to emit one seek step.
    /// Raise for fewer/slower steps; lower for faster scrubbing.
    public var pinchSeekStepScale: Double = 0.45
    /// Minimum seconds between consecutive horizontal pinch-seek events (rate limit).
    public var pinchSeekMinInterval: Double = 0.28

    // MARK: Pose stability

    /// Consecutive frames a discrete pose (open, fist, point) must persist before it is "stable".
    /// Raise if single-frame glitches cause actions; lower if gestures feel sluggish.
    public var stableFrames: Int = 3
    /// Consecutive frames for continuous poses (pinch, two-finger). Higher than `stableFrames`
    /// because opening/closing a hand can pass through a pinch-like shape for a frame or two.
    public var continuousStableFrames: Int = 5
    /// Consecutive frames a continuous pose may be broken before it ends.
    public var continuousBreakFrames: Int = 4
    /// Frames with no hand before "hand lost" is declared (brief dropouts are ignored).
    public var handLostFrames: Int = 6

    // MARK: Open/close transitions (play / pause)

    /// Minimum seconds the start pose (fist or open hand) must be held before a transition counts.
    /// Raise if casual hand movement triggers play/pause.
    public var transitionStartHold: Double = 0.15
    /// Max seconds from leaving the start pose to reaching the end pose (spec: ~800 ms).
    public var transitionWindow: Double = 0.8
    /// Max palm-centre movement (image units) during a transition. Larger movement = "looked like a swipe".
    public var transitionMaxMove: Double = 0.09

    // MARK: Swipe (seek)

    /// Seconds of motion examined for a swipe.
    public var swipeWindow: Double = 0.35
    /// Minimum horizontal travel (image width fraction) within the window.
    /// Raise if repositioning the hand seeks; lower if real swipes are missed.
    public var swipeMinDistance: Double = 0.16
    /// Minimum peak horizontal speed (image widths / second).
    public var swipeMinSpeed: Double = 0.9
    /// Horizontal travel must exceed vertical travel by this factor.
    public var swipeMinStraightness: Double = 1.8
    /// Fraction of samples in the window that must be an open-ish hand.
    public var swipeOpenFraction: Double = 0.75
    /// Seconds during which a swipe in the opposite direction (the return stroke) is ignored.
    public var swipeReturnSuppression: Double = 1.0

    // MARK: Point and hold (track skip)

    /// Seconds a point must be held still (spec: ~400 ms). Also user-adjustable in Settings.
    public var pointHoldDuration: Double = 0.4
    /// Max cosine-distance from horizontal: |direction.x| must be ≥ this (0.82 ≈ within 35°).
    /// Lower if sideways points are missed; raise if upward points trigger skips.
    public var pointMinHorizontal: Double = 0.82
    /// Max palm drift (image units) during the hold before the hold restarts.
    public var pointMaxDrift: Double = 0.05
    /// Seconds an upward point must be held before the "point sideways" hint appears.
    public var pointUpHintDelay: Double = 0.7

    // MARK: Continuous gestures

    /// Per-frame vertical movement (image units, after smoothing) ignored as jitter for scroll/volume.
    public var continuousDeadZone: Double = 0.0025
    /// EMA weight for continuous-gesture vertical position.
    public var continuousSmoothing: Double = 0.5

    // MARK: Cooldowns

    /// Seconds after a discrete gesture before another discrete gesture can fire.
    public var discreteCooldown: Double = 0.7
    /// Minimum seconds between "not sure" hints (constant uncertainty feedback is noise).
    public var notSureMinInterval: Double = 2.0

    // MARK: Tracking quality (scale in image units)

    /// Hand smaller than this → "Move a little closer".
    public var handTooFarScale: Double = 0.07
    /// Hand larger than this → "Move back".
    public var handTooCloseScale: Double = 0.30
    /// Palm centre closer than this to an image edge → "partly out of frame".
    public var edgeMargin: Double = 0.06
    /// Mean luma (0...1) below which the image is "too dark".
    public var darkLuma: Double = 0.12
    /// Minimum per-joint confidence accepted from Vision.
    public var minJointConfidence: Double = 0.3

    // MARK: Personal enrollment kNN pose classifier (Phase 1)

    /// Number of nearest neighbours voted in Personal mode kNN pose classification.
    public var knnK: Int = 5
    /// Maximum mean Euclidean distance (in normalised feature space) to accept a match.
    /// Lower = stricter (more "not sure" rejections, fewer false activations); raise if enrolled poses are missed.
    public var knnMaxDistance: Double = 2.6
    /// Minimum relative distance margin ((d2 - d1) / max(d2, 1e-6)) between best and second-best class.
    /// Raise if confusion pairs (e.g. pinch vs fist) still occur; lower if confident gestures are rejected.
    public var knnMinMargin: Double = 0.12
    /// Minimum quality-gate mean joint confidence required to accept an enrollment sample.
    public var enrollmentMinConfidence: Double = 0.55

    public init() {}

    public static let `default` = GestureThresholds()

    /// Applies the user's sensitivity (0 = needs very deliberate gestures, 1 = very sensitive)
    /// and hold duration. Sensitivity 0.5 returns the defaults.
    public func adjusted(sensitivity: Double, holdDuration: Double?) -> GestureThresholds {
        var t = self
        let s = max(0, min(1, sensitivity))
        // factor: 1.3 at s=0 (stricter), 1.0 at 0.5, 0.75 at s=1 (looser)
        let f = s < 0.5 ? 1.3 - 0.6 * s : 1.0 - 0.5 * (s - 0.5)
        t.pinchDeadZoneScale *= f
        t.pinchSeekStepScale *= f
        t.transitionStartHold *= f
        t.transitionWindow /= f          // looser → more time allowed
        t.transitionMaxMove /= f
        t.pinchEngage /= f
        t.pinchRelease /= f
        if let hold = holdDuration { t.pointHoldDuration = hold }
        return t
    }
}
