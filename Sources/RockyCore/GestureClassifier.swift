import Foundation

public enum HorizontalDirection: String, Codable { case left, right }

/// Why the classifier thinks the user nearly did something (drives "Not sure" + setup hints).
public enum NearMiss: String, Codable {
    case transitionMovedSideways   // opened/closed hand while moving sideways
    case transitionTooSlow         // opened/closed hand, but too slowly
    case pointNotHorizontal        // index finger pointing up rather than sideways
    case pinchNotClosed            // thumb near index but not touching
}

public enum GestureEvent: Equatable {
    case handFound
    case handLost
    case poseChanged(HandPose)                    // stable pose changed (hand-state indicator)
    case play
    case pause
    case seek(HorizontalDirection)                // left = rewind, right = fast-forward
    case trackSkip(HorizontalDirection)           // left = previous, right = next
    case holdProgress(HorizontalDirection, Double)
    case holdCancelled
    case volumeBegan
    case volumeChanged(Double)                    // vertical delta in image units, + = up
    case volumeEnded
    case scrollBegan
    case scrollChanged(Double)                    // vertical delta in image units, + = hand moved up
    case scrollEnded
    case notSure(NearMiss)

    public var isDiscreteAction: Bool {
        switch self {
        case .play, .pause, .seek, .trackSkip: return true
        default: return false
        }
    }
}

/// Spec §4.7 states.
public enum ClassifierState: String, Codable {
    case idle, tracking, closedHand, openHand, pinching, twoFinger, pointing, cooldown
}

/// The gesture state machine (spec §4.7). Pure logic over `HandFrame`s — no camera, no Vision.
/// Only one gesture owns the hand at a time; single-frame classifications never trigger actions.
public final class GestureClassifier {

    public private(set) var thresholds: GestureThresholds
    public private(set) var state: ClassifierState = .idle
    /// Human-readable explanation of the last state change (for diagnostics/debug overlay).
    public private(set) var lastReason: String = "start"
    public private(set) var lastFeatures: PoseFeatures?
    public private(set) var rawPose: HandPose = .unknown
    public private(set) var stablePose: HandPose = .unknown
    public private(set) var holdFraction: Double = 0
    /// Called whenever `state` changes, with the reason.
    public var onStateChange: ((ClassifierState, String) -> Void)?

    private let extractor: FeatureExtractor
    private var handPresent = false
    private var missingFrames = 0

    // Stable-pose tracking
    private var candidatePose: HandPose = .unknown
    private var candidateCount = 0
    private var stableSince: Double = 0
    private var stableStartCenter: Vec2 = .zero

    // Transition bookkeeping: when the hand last *left* a held fist/open pose.
    private var leftFist: (t: Double, c: Vec2)?
    private var leftOpen: (t: Double, c: Vec2)?
    private var stableRestRatio: Double = 0
    private var transitionStartAt: Double?

    // Continuous gesture ownership
    private enum Continuous { case volume, scroll }
    private var continuous: Continuous?
    private var continuousBreak = 0
    private var continuousY: Double = 0
    private var continuousLastY: Double = 0
    private var continuousEnterCount = 0

    // Discrete gesture state
    private var cooldownUntil: Double = -1
    private var lastSwipe: (t: Double, dir: HorizontalDirection)?
    private var swipeSamples: [(t: Double, c: Vec2, open: Bool, vx: Double)] = []
    private var pointStart: (t: Double, c: Vec2, dir: HorizontalDirection)?
    private var pointLatched = false
    private var pointUpSince: Double?
    private var pointUpHinted = false
    private var pinchNearSince: Double?
    private var lastNotSure: Double = -100

    public var isPersonalMode: Bool { extractor.personalClassifier != nil }
    public var lastPersonalMatch: PersonalPoseMatch? { extractor.lastPersonalMatch }

    public init(thresholds: GestureThresholds = .default, personalProfile: EnrollmentProfile? = nil) {
        self.thresholds = thresholds
        let pc = personalProfile.flatMap { $0.isUsable ? PersonalPoseClassifier(profile: $0, thresholds: thresholds) : nil }
        self.extractor = FeatureExtractor(thresholds: thresholds, personalClassifier: pc)
    }

    public func setPersonalProfile(_ profile: EnrollmentProfile?) {
        if let profile, profile.isUsable {
            extractor.personalClassifier = PersonalPoseClassifier(profile: profile, thresholds: thresholds)
        } else {
            extractor.personalClassifier = nil
        }
    }

    public func update(thresholds: GestureThresholds) {
        self.thresholds = thresholds
        extractor.thresholds = thresholds
    }

    public func reset() {
        extractor.reset()
        handPresent = false
        missingFrames = 0
        candidatePose = .unknown; candidateCount = 0
        stablePose = .unknown; rawPose = .unknown
        leftFist = nil; leftOpen = nil; transitionStartAt = nil; stableRestRatio = 0
        continuous = nil; continuousBreak = 0; continuousEnterCount = 0
        swipeSamples = []; pointStart = nil; pointLatched = false
        pointUpSince = nil; pointUpHinted = false; pinchNearSince = nil
        holdFraction = 0
        lastFeatures = nil
        setState(.idle, "reset")
    }

    /// Feed one frame (or `nil` when no hand was seen). Returns the events produced by this frame.
    public func process(_ frame: HandFrame?, time: Double) -> [GestureEvent] {
        var events: [GestureEvent] = []
        let t = thresholds

        guard let frame = frame, let f = extractor.extract(frame) else {
            missingFrames += 1
            if handPresent && missingFrames >= t.handLostFrames {
                endContinuous(&events, reason: "hand lost")
                if pointStart != nil { events.append(.holdCancelled); pointStart = nil; holdFraction = 0 }
                handPresent = false
                extractor.reset()
                candidatePose = .unknown; candidateCount = 0
                stablePose = .unknown; rawPose = .unknown
                leftFist = nil; leftOpen = nil; swipeSamples = []
                lastFeatures = nil
                events.append(.handLost)
                setState(.idle, "no hand for \(missingFrames) frames")
            }
            return events
        }
        missingFrames = 0
        lastFeatures = f
        rawPose = f.pose
        if !handPresent {
            handPresent = true
            events.append(.handFound)
            setState(.tracking, "hand seen")
        }

        // ---- Continuous gestures own the hand while their pose holds.
        if let c = continuous {
            let holds: Bool
            switch c {
            case .volume: holds = f.isPinching && f.pose != .fist
            case .scroll: holds = f.pose == .twoFinger || (f.fingerStates[0] == .extended && f.fingerStates[1] == .extended
                                                           && f.pinchDistance > t.pinchRelease && f.pose != .open)
            }
            if holds { continuousBreak = 0 } else { continuousBreak += 1 }
            if continuousBreak >= t.continuousBreakFrames {
                endContinuous(&events, reason: "pose broke")
            } else {
                continuousY += (f.center.y - continuousY) * t.continuousSmoothing
                let dy = continuousY - continuousLastY
                if abs(dy) >= t.continuousDeadZone {
                    continuousLastY = continuousY
                    events.append(c == .volume ? .volumeChanged(dy) : .scrollChanged(dy))
                }
                updateStable(f, &events, allowDiscrete: false)
                return events
            }
        }

        updateStable(f, &events, allowDiscrete: true)

        // ---- Enter continuous gestures (need more stable frames than discrete poses).
        if continuous == nil {
            if f.pose == .pinch || f.pose == .twoFinger {
                if candidatePose == f.pose { continuousEnterCount = candidateCount } else { continuousEnterCount = 0 }
                if continuousEnterCount >= t.continuousStableFrames {
                    if pointStart != nil { events.append(.holdCancelled); pointStart = nil; holdFraction = 0 }
                    continuous = f.pose == .pinch ? .volume : .scroll
                    continuousBreak = 0
                    continuousY = f.center.y
                    continuousLastY = f.center.y
                    // A pinch/two-finger interrupts any pending open/close transition.
                    leftFist = nil; leftOpen = nil
                    events.append(continuous == .volume ? .volumeBegan : .scrollBegan)
                    setState(continuous == .volume ? .pinching : .twoFinger, "\(f.pose.rawValue) held \(continuousEnterCount) frames")
                    return events
                }
            }
        }

        let now = time
        let inCooldown = now < cooldownUntil

        // ---- Swipe (seek). Speed is the separator from pointing.
        swipeSamples.append((f.timestamp, f.center, f.isOpenish, f.velocity.x))
        swipeSamples.removeAll { f.timestamp - $0.t > t.swipeWindow }
        if !inCooldown, swipeSamples.count >= 4, let first = swipeSamples.first {
            let dx = f.center.x - first.c.x
            let dy = f.center.y - first.c.y
            let openFrac = Double(swipeSamples.filter { $0.open }.count) / Double(swipeSamples.count)
            let peak = swipeSamples.map { abs($0.vx) }.max() ?? 0
            if abs(dx) >= t.swipeMinDistance, peak >= t.swipeMinSpeed,
               abs(dx) >= t.swipeMinStraightness * abs(dy), openFrac >= t.swipeOpenFraction, first.open {
                let dir: HorizontalDirection = dx > 0 ? .right : .left
                let isReturn = lastSwipe.map { $0.dir != dir && now - $0.t < t.swipeReturnSuppression } ?? false
                swipeSamples = []
                if !isReturn {
                    lastSwipe = (now, dir)
                    fireDiscrete(.seek(dir), &events, now: now,
                                 reason: String(format: "swipe dx=%.2f peak=%.2f open=%.0f%%", dx, peak, openFrac * 100))
                    leftFist = nil; leftOpen = nil
                    return events
                } else {
                    lastSwipe = (now, lastSwipe!.dir)   // extend suppression while hand returns
                }
            }
        }

        // ---- Point and hold (track skip).
        if stablePose.isPoint && !pointLatched {
            let dir: HorizontalDirection = stablePose == .pointRight ? .right : .left
            if inCooldown {
                // wait silently
            } else if let ps = pointStart, ps.dir == dir {
                if f.center.distance(to: ps.c) > t.pointMaxDrift || abs(f.velocity.x) > t.swipeMinSpeed * 0.6 {
                    pointStart = (now, f.center, dir)   // drifting: restart hold
                    holdFraction = 0
                    events.append(.holdProgress(dir, 0))
                } else {
                    holdFraction = min(1, (now - ps.t) / max(t.pointHoldDuration, 0.05))
                    if holdFraction >= 1 {
                        pointStart = nil
                        pointLatched = true
                        holdFraction = 0
                        fireDiscrete(.trackSkip(dir), &events, now: now, reason: "point \(dir.rawValue) held")
                        return events
                    }
                    events.append(.holdProgress(dir, holdFraction))
                }
            } else {
                pointStart = (now, f.center, dir)
                holdFraction = 0
                events.append(.holdProgress(dir, 0))
            }
        } else if pointStart != nil {
            pointStart = nil
            holdFraction = 0
            events.append(.holdCancelled)
        }
        if !stablePose.isPoint { pointLatched = false }

        // ---- Near-miss hints (sparingly).
        if stablePose == .pointOther {
            if pointUpSince == nil { pointUpSince = now }
            if !pointUpHinted, let s = pointUpSince, now - s > t.pointUpHintDelay {
                pointUpHinted = true
                notSure(.pointNotHorizontal, &events, now: now)
            }
        } else { pointUpSince = nil; pointUpHinted = false }

        if f.pose == .unknown && !f.isPinching && f.pinchDistance < t.pinchNearMiss && f.fingerStates[0] != .extended
            && f.curledCount <= 1 {
            if pinchNearSince == nil { pinchNearSince = now }
            if let s = pinchNearSince, now - s > 0.8 {
                pinchNearSince = now + 5   // don't repeat for a while
                notSure(.pinchNotClosed, &events, now: now)
            }
        } else if let s = pinchNearSince, s <= now { pinchNearSince = nil }

        refreshState(now)
        return events
    }

    // MARK: - Internals

    private func updateStable(_ f: PoseFeatures, _ events: inout [GestureEvent], allowDiscrete: Bool) {
        let t = thresholds
        let meanRatio = f.fingerRatios.reduce(0, +) / Double(max(1, f.fingerRatios.count))
        // Track when fingers first start moving away from a held fist/open resting ratio,
        // so very slow openings/closings measure their true duration rather than just the gap between hysteresis thresholds.
        if (stablePose == .fist || stablePose == .open), (f.timestamp - stableSince) >= t.transitionStartHold {
            let delta = stablePose == .fist ? (meanRatio - stableRestRatio) : (stableRestRatio - meanRatio)
            if delta > 0.08 {
                if transitionStartAt == nil { transitionStartAt = f.timestamp }
            } else if delta < 0.03 {
                transitionStartAt = nil
                stableRestRatio = stablePose == .fist ? min(stableRestRatio, meanRatio) : max(stableRestRatio, meanRatio)
            }
        }

        if stablePose == .fist && f.pose != .fist && leftFist == nil && (f.timestamp - stableSince) >= t.transitionStartHold {
            leftFist = (transitionStartAt ?? f.timestamp, stableStartCenter)
        }
        if stablePose == .open && f.pose != .open && leftOpen == nil && (f.timestamp - stableSince) >= t.transitionStartHold {
            leftOpen = (transitionStartAt ?? f.timestamp, stableStartCenter)
        }

        if f.pose == candidatePose { candidateCount += 1 } else { candidatePose = f.pose; candidateCount = 1 }
        let needed = t.stableFrames
        guard candidateCount >= needed, candidatePose != stablePose else { return }

        let previous = stablePose
        let heldFor = f.timestamp - stableSince
        let now = f.timestamp

        if previous == .fist && heldFor >= t.transitionStartHold && leftFist == nil { leftFist = (transitionStartAt ?? now, stableStartCenter) }
        if previous == .open && heldFor >= t.transitionStartHold && leftOpen == nil { leftOpen = (transitionStartAt ?? now, stableStartCenter) }

        stablePose = candidatePose
        stableSince = now
        stableStartCenter = f.center
        stableRestRatio = meanRatio
        transitionStartAt = nil
        events.append(.poseChanged(stablePose))

        guard allowDiscrete else { return }

        // Transition gestures: closed → open = play, open → closed = pause.
        if stablePose == .open, let lf = leftFist {
            leftFist = nil
            handleTransition(.play, from: lf, f, &events)
        } else if stablePose == .fist, let lo = leftOpen {
            leftOpen = nil
            handleTransition(.pause, from: lo, f, &events)
        }
        // Any other settled pose (pinch, point, two-finger) cancels a pending transition.
        if stablePose != .unknown && stablePose != .open && stablePose != .fist { leftFist = nil; leftOpen = nil }
        if stablePose == .open { leftOpen = nil }
        if stablePose == .fist { leftFist = nil }
    }

    private func handleTransition(_ event: GestureEvent, from start: (t: Double, c: Vec2), _ f: PoseFeatures,
                                  _ events: inout [GestureEvent]) {
        let t = thresholds
        let now = f.timestamp
        let elapsed = now - start.t
        let moved = abs(f.center.x - start.c.x)
        if moved > t.transitionMaxMove {
            notSure(.transitionMovedSideways, &events, now: now, force: true)
            return
        }
        if elapsed > t.transitionWindow {
            if elapsed < t.transitionWindow * 2.5 { notSure(.transitionTooSlow, &events, now: now, force: true) }
            return
        }
        if now < cooldownUntil { return }
        fireDiscrete(event, &events, now: now,
                     reason: String(format: "%@ in %.0f ms, moved %.3f", event == .play ? "fist→open" : "open→fist", elapsed * 1000, moved))
    }

    private func fireDiscrete(_ e: GestureEvent, _ events: inout [GestureEvent], now: Double, reason: String) {
        events.append(e)
        cooldownUntil = now + thresholds.discreteCooldown
        setState(.cooldown, "fired \(e) — \(reason)")
    }

    private func notSure(_ m: NearMiss, _ events: inout [GestureEvent], now: Double, force: Bool = false) {
        if !force && now - lastNotSure < thresholds.notSureMinInterval { return }
        lastNotSure = now
        events.append(.notSure(m))
        lastReason = "not sure: \(m.rawValue)"
        onStateChange?(state, lastReason)
    }

    private func endContinuous(_ events: inout [GestureEvent], reason: String) {
        guard let c = continuous else { return }
        continuous = nil
        continuousBreak = 0
        continuousEnterCount = 0
        events.append(c == .volume ? .volumeEnded : .scrollEnded)
        setState(.tracking, "\(c == .volume ? "pinch" : "two-finger") ended: \(reason)")
    }

    private func refreshState(_ now: Double) {
        guard handPresent else { setState(.idle, "no hand"); return }
        if continuous != nil { return }
        if now < cooldownUntil { if state != .cooldown { setState(.cooldown, "cooling down") }; return }
        let s: ClassifierState
        switch stablePose {
        case .fist: s = .closedHand
        case .open: s = .openHand
        case .pointLeft, .pointRight: s = .pointing
        default: s = .tracking
        }
        if s != state { setState(s, "stable pose \(stablePose.rawValue)") }
    }

    private func setState(_ s: ClassifierState, _ reason: String) {
        let changed = s != state
        state = s
        lastReason = reason
        if changed || s == .cooldown { onStateChange?(s, reason) }
    }
}
