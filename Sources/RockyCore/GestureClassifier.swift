import Foundation

public enum HorizontalDirection: String, Codable { case left, right }

/// Why the classifier thinks the user nearly did something (drives "Not sure" + setup hints).
public enum NearMiss: String, Codable {
    case transitionMovedSideways   // opened/closed hand while moving sideways
    case transitionTooSlow         // opened/closed hand, but too slowly
    case pointNotHorizontal        // index finger pointing up rather than sideways
    case pinchNotClosed            // thumb near index but not touching
}

/// Explicit pinch-grab state machine (volume vertical / seek horizontal with axis locking).
public enum PinchState: String, Codable, Equatable {
    case noPinch = "NoPinch"
    case pinchEngaged = "PinchEngaged"
    case axisLockedVertical = "AxisLockedVertical"
    case axisLockedHorizontal = "AxisLockedHorizontal"
}

/// Live debug telemetry for the pinch axis-lock state machine.
public struct PinchDebugInfo: Equatable {
    public var state: PinchState = .noPinch
    public var pinchDistance: Double = 0
    public var anchorDxNorm: Double = 0
    public var anchorDyNorm: Double = 0
    public var axisDecision: String = "undecided"
    public var axisDominanceRatio: Double = 0
    public var seekAccumulatorNorm: Double = 0
    public var lastSeekDirection: HorizontalDirection? = nil
    public var seekStepsEmitted: Int = 0
    public var volumeEventsEmitted: Int = 0

    public init(
        state: PinchState = .noPinch,
        pinchDistance: Double = 0,
        anchorDxNorm: Double = 0,
        anchorDyNorm: Double = 0,
        axisDecision: String = "undecided",
        axisDominanceRatio: Double = 0,
        seekAccumulatorNorm: Double = 0,
        lastSeekDirection: HorizontalDirection? = nil,
        seekStepsEmitted: Int = 0,
        volumeEventsEmitted: Int = 0
    ) {
        self.state = state
        self.pinchDistance = pinchDistance
        self.anchorDxNorm = anchorDxNorm
        self.anchorDyNorm = anchorDyNorm
        self.axisDecision = axisDecision
        self.axisDominanceRatio = axisDominanceRatio
        self.seekAccumulatorNorm = seekAccumulatorNorm
        self.lastSeekDirection = lastSeekDirection
        self.seekStepsEmitted = seekStepsEmitted
        self.volumeEventsEmitted = volumeEventsEmitted
    }
}

public enum GestureEvent: Equatable {
    case handFound
    case handLost
    case poseChanged(HandPose)                    // stable pose changed (hand-state indicator)
    case play
    case pause
    case seek(HorizontalDirection)                // left = rewind, right = fast-forward (pinch-horizontal ONLY)
    case trackSkip(HorizontalDirection)           // left = previous, right = next (point-and-hold ONLY)
    case holdProgress(HorizontalDirection, Double)
    case holdCancelled
    case pinchEngaged                             // grab engaged, axis undecided
    case pinchAxisLockedVertical                  // locked vertical -> volume only
    case pinchAxisLockedHorizontal                // locked horizontal -> seek only
    case pinchReleased                            // grab released -> NoPinch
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
    public private(set) var pinchState: PinchState = .noPinch
    public private(set) var pinchDebug: PinchDebugInfo = PinchDebugInfo()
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

    // Explicit pinch grab state machine (NoPinch -> PinchEngaged -> AxisLockedVertical / AxisLockedHorizontal)
    private var pinchBreakFrames = 0
    private var pinchAnchor: Vec2 = .zero
    private var pinchAnchorScale: Double = 0.12
    private var pinchLastX: Double = 0
    private var pinchSeekAccumulatorNorm: Double = 0
    private var lastPinchSeekAt: Double = -100

    // Two-finger scroll continuous ownership
    private var scrollActive = false
    private var scrollBreakFrames = 0
    private var continuousY: Double = 0
    private var continuousLastY: Double = 0
    private var continuousEnterCount = 0

    // Discrete gesture state (open-hand swipe seek removed — pinch-horizontal is the ONLY seek path)
    private var cooldownUntil: Double = -1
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
        pinchState = .noPinch; pinchBreakFrames = 0; pinchSeekAccumulatorNorm = 0; lastPinchSeekAt = -100
        pinchDebug = PinchDebugInfo()
        scrollActive = false; scrollBreakFrames = 0; continuousEnterCount = 0
        pointStart = nil; pointLatched = false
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
                endPinch(&events, reason: "hand lost")
                endScroll(&events, reason: "hand lost")
                if pointStart != nil { events.append(.holdCancelled); pointStart = nil; holdFraction = 0 }
                handPresent = false
                extractor.reset()
                candidatePose = .unknown; candidateCount = 0
                stablePose = .unknown; rawPose = .unknown
                leftFist = nil; leftOpen = nil
                lastFeatures = nil
                events.append(.handLost)
                setState(.idle, "no hand for \(missingFrames) frames")
            }
            return events
        }
        missingFrames = 0
        lastFeatures = f
        rawPose = f.pose
        pinchDebug.pinchDistance = f.pinchDistance
        if !handPresent {
            handPresent = true
            events.append(.handFound)
            setState(.tracking, "hand seen")
        }

        // ---- 1. Explicit Pinch Grab State Machine (owns hand while pinched)
        if pinchState != .noPinch {
            let holds = f.isPinching && f.pose != .fist
            if holds { pinchBreakFrames = 0 } else { pinchBreakFrames += 1 }
            if pinchBreakFrames >= t.continuousBreakFrames {
                endPinch(&events, reason: "pinch released")
            } else {
                processActivePinch(f, time: time, events: &events)
                updateStable(f, &events, allowDiscrete: false)
                return events
            }
        }

        // ---- 2. Two-Finger Scroll Continuous Ownership (owns hand while held)
        if scrollActive {
            let holds = f.pose == .twoFinger || (f.fingerStates[0] == .extended && f.fingerStates[1] == .extended
                                                 && f.pinchDistance > t.pinchRelease && f.pose != .open)
            if holds { scrollBreakFrames = 0 } else { scrollBreakFrames += 1 }
            if scrollBreakFrames >= t.continuousBreakFrames {
                endScroll(&events, reason: "pose broke")
            } else {
                continuousY += (f.center.y - continuousY) * t.continuousSmoothing
                let dy = continuousY - continuousLastY
                if abs(dy) >= t.continuousDeadZone {
                    continuousLastY = continuousY
                    events.append(.scrollChanged(dy))
                }
                updateStable(f, &events, allowDiscrete: false)
                return events
            }
        }

        updateStable(f, &events, allowDiscrete: true)

        // ---- Enter PinchEngaged or Two-Finger Scroll (requires stability frames)
        if pinchState == .noPinch && !scrollActive {
            if f.pose == .pinch {
                continuousEnterCount = (candidatePose == .pinch) ? candidateCount : 0
                if continuousEnterCount >= t.pinchStabilityFrames {
                    if pointStart != nil { events.append(.holdCancelled); pointStart = nil; holdFraction = 0 }
                    pinchState = .pinchEngaged
                    pinchBreakFrames = 0
                    pinchAnchor = f.center
                    pinchAnchorScale = max(f.scale, 0.05)
                    pinchLastX = f.center.x
                    pinchSeekAccumulatorNorm = 0
                    pinchDebug = PinchDebugInfo(
                        state: .pinchEngaged,
                        pinchDistance: f.pinchDistance,
                        anchorDxNorm: 0,
                        anchorDyNorm: 0,
                        axisDecision: "undecided (dead zone)",
                        axisDominanceRatio: 0,
                        seekAccumulatorNorm: 0,
                        lastSeekDirection: nil,
                        seekStepsEmitted: 0,
                        volumeEventsEmitted: 0
                    )
                    leftFist = nil; leftOpen = nil
                    events.append(.pinchEngaged)
                    setState(.pinching, "PinchEngaged after \(continuousEnterCount) frames")
                    return events
                }
            } else if f.pose == .twoFinger {
                continuousEnterCount = (candidatePose == .twoFinger) ? candidateCount : 0
                if continuousEnterCount >= t.continuousStableFrames {
                    if pointStart != nil { events.append(.holdCancelled); pointStart = nil; holdFraction = 0 }
                    scrollActive = true
                    scrollBreakFrames = 0
                    continuousY = f.center.y
                    continuousLastY = f.center.y
                    leftFist = nil; leftOpen = nil
                    events.append(.scrollBegan)
                    setState(.twoFinger, "twoFinger held \(continuousEnterCount) frames")
                    return events
                }
            }
        }

        let now = time
        let inCooldown = now < cooldownUntil

        // NOTE: Open-hand swipe seek has been removed from the default gesture map.
        // Pinch + horizontal movement (AxisLockedHorizontal) is the ONLY seek path.

        // ---- Point and hold (track skip ONLY — never seek).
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

    private func processActivePinch(_ f: PoseFeatures, time now: Double, events: inout [GestureEvent]) {
        let t = thresholds
        let dxNorm = (f.center.x - pinchAnchor.x) / pinchAnchorScale
        let dyNorm = (f.center.y - pinchAnchor.y) / pinchAnchorScale
        pinchDebug.anchorDxNorm = dxNorm
        pinchDebug.anchorDyNorm = dyNorm
        pinchDebug.pinchDistance = f.pinchDistance

        switch pinchState {
        case .noPinch:
            return

        case .pinchEngaged:
            let absX = abs(dxNorm)
            let absY = abs(dyNorm)
            let dist = (dxNorm * dxNorm + dyNorm * dyNorm).squareRoot()
            let ratio = max(absX, absY) / max(min(absX, absY), 1e-4)
            pinchDebug.axisDominanceRatio = ratio

            if dist < t.pinchDeadZoneScale {
                pinchDebug.axisDecision = String(format: "undecided (in dead zone %.2f < %.2f)", dist, t.pinchDeadZoneScale)
                return
            }

            if absX >= t.pinchAxisDominanceRatio * absY {
                pinchState = .axisLockedHorizontal
                pinchLastX = f.center.x
                pinchSeekAccumulatorNorm = dxNorm
                pinchDebug.state = .axisLockedHorizontal
                pinchDebug.axisDecision = String(format: "locked HORIZONTAL (ratio %.2f >= %.2f)", ratio, t.pinchAxisDominanceRatio)
                pinchDebug.seekAccumulatorNorm = pinchSeekAccumulatorNorm
                events.append(.pinchAxisLockedHorizontal)
                setState(.pinching, pinchDebug.axisDecision)
                emitPinchSeekIfReady(time: now, events: &events)
            } else if absY >= t.pinchAxisDominanceRatio * absX {
                pinchState = .axisLockedVertical
                continuousY = f.center.y
                continuousLastY = f.center.y
                pinchDebug.state = .axisLockedVertical
                pinchDebug.axisDecision = String(format: "locked VERTICAL (ratio %.2f >= %.2f)", ratio, t.pinchAxisDominanceRatio)
                events.append(.pinchAxisLockedVertical)
                events.append(.volumeBegan)
                setState(.pinching, pinchDebug.axisDecision)
            } else {
                pinchDebug.axisDecision = String(format: "undecided diagonal (ratio %.2f < %.2f)", ratio, t.pinchAxisDominanceRatio)
            }

        case .axisLockedVertical:
            // Vertical movement changes volume ONLY; horizontal movement is ignored completely.
            continuousY += (f.center.y - continuousY) * t.continuousSmoothing
            let dy = continuousY - continuousLastY
            if abs(dy) >= t.continuousDeadZone {
                continuousLastY = continuousY
                pinchDebug.volumeEventsEmitted += 1
                events.append(.volumeChanged(dy))
            }

        case .axisLockedHorizontal:
            // Horizontal movement accumulates seek steps ONLY; vertical movement is ignored completely.
            let stepDxNorm = (f.center.x - pinchLastX) / pinchAnchorScale
            pinchLastX = f.center.x
            pinchSeekAccumulatorNorm += stepDxNorm
            pinchDebug.seekAccumulatorNorm = pinchSeekAccumulatorNorm
            emitPinchSeekIfReady(time: now, events: &events)
        }
    }

    private func emitPinchSeekIfReady(time now: Double, events: inout [GestureEvent]) {
        let t = thresholds
        guard abs(pinchSeekAccumulatorNorm) >= t.pinchSeekStepScale else { return }
        guard (now - lastPinchSeekAt) >= t.pinchSeekMinInterval else { return }
        let dir: HorizontalDirection = pinchSeekAccumulatorNorm > 0 ? .right : .left
        pinchSeekAccumulatorNorm -= (dir == .right ? 1.0 : -1.0) * t.pinchSeekStepScale
        lastPinchSeekAt = now
        pinchDebug.seekAccumulatorNorm = pinchSeekAccumulatorNorm
        pinchDebug.lastSeekDirection = dir
        pinchDebug.seekStepsEmitted += 1
        events.append(.seek(dir))
        setState(.pinching, String(format: "pinch-seek %@ (step #%d, rem=%.2f)", dir.rawValue, pinchDebug.seekStepsEmitted, pinchSeekAccumulatorNorm))
    }

    private func endPinch(_ events: inout [GestureEvent], reason: String) {
        guard pinchState != .noPinch else { return }
        let wasVertical = (pinchState == .axisLockedVertical)
        pinchState = .noPinch
        pinchBreakFrames = 0
        continuousEnterCount = 0
        pinchSeekAccumulatorNorm = 0
        pinchDebug.state = .noPinch
        pinchDebug.seekAccumulatorNorm = 0
        pinchDebug.axisDecision = "released (\(reason))"
        if wasVertical { events.append(.volumeEnded) }
        events.append(.pinchReleased)
        setState(.tracking, "pinch ended: \(reason)")
    }

    private func endScroll(_ events: inout [GestureEvent], reason: String) {
        guard scrollActive else { return }
        scrollActive = false
        scrollBreakFrames = 0
        continuousEnterCount = 0
        events.append(.scrollEnded)
        setState(.tracking, "two-finger ended: \(reason)")
    }

    private func refreshState(_ now: Double) {
        guard handPresent else { setState(.idle, "no hand"); return }
        if pinchState != .noPinch || scrollActive { return }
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
