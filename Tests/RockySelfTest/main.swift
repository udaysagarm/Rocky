import Foundation
import RockyCore

// Classifier + activation tests using synthetic joint fixtures.
// Run with: swift run RockySelfTest
// (A plain executable so it works with Command Line Tools, which ship without XCTest.)

var failures = 0
var passes = 0
func check(_ cond: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if cond { passes += 1; print("  ✓ \(name)") } else { failures += 1; print("  ✗ \(name) \(detail())") }
}

let dt = 1.0 / 30.0

final class Run {
    let c = GestureClassifier()
    var t = 0.0
    var events: [GestureEvent] = []
    func feed(_ f: HandFrame?) { events += c.process(f, time: t); t += dt }
    func hold(_ pose: HandPose, _ seconds: Double, at center: Vec2 = Vec2(0.5, 0.5)) {
        for _ in 0..<Int(seconds / dt) { feed(SyntheticHand.frame(pose, center: center, t: t)) }
    }
    func move(_ pose: HandPose, from a: Vec2, to b: Vec2, seconds: Double) {
        let n = max(1, Int(seconds / dt))
        for i in 0...n { feed(SyntheticHand.frame(pose, center: a.lerp(to: b, Double(i) / Double(n)), t: t)) }
    }
    func transition(_ a: HandPose, _ b: HandPose, seconds: Double, from p0: Vec2 = Vec2(0.5, 0.5), to p1: Vec2? = nil) {
        let n = max(1, Int(seconds / dt))
        for i in 0...n {
            let k = Double(i) / Double(n)
            feed(SyntheticHand.blend(a, b, k, center: p0.lerp(to: p1 ?? p0, k), t: t))
        }
    }
    func none(_ seconds: Double) { for _ in 0..<Int(seconds / dt) { feed(nil) } }
    func count(_ e: GestureEvent) -> Int { events.filter { $0 == e }.count }
    var discrete: [GestureEvent] { events.filter { $0.isDiscreteAction } }
}

print("Pose classification")
do {
    for pose in [HandPose.open, .fist, .pinch, .twoFinger, .pointLeft, .pointRight] {
        let ex = FeatureExtractor(thresholds: .default)
        var f: PoseFeatures?
        for i in 0..<5 { f = ex.extract(SyntheticHand.frame(pose, center: Vec2(0.5, 0.5), t: Double(i) * dt)) }
        check(f?.pose == pose, "\(pose.rawValue) classified", "got \(String(describing: f?.pose)) ratios \(f?.fingerRatios ?? []) pinch \(f?.pinchDistance ?? -1)")
    }
    // Distance independence
    let ex = FeatureExtractor(thresholds: .default)
    var f: PoseFeatures?
    for i in 0..<5 { f = ex.extract(SyntheticHand.frame(.pinch, center: Vec2(0.5, 0.5), scale: 0.25, t: Double(i) * dt)) }
    check(f?.pose == .pinch, "pinch classified when hand is close (scale 0.25)")
}

print("Play / pause transitions")
do {
    let r = Run()
    r.hold(.fist, 0.5); r.transition(.fist, .open, seconds: 0.25); r.hold(.open, 0.6)
    check(r.discrete == [.play], "fist → open fires exactly one play", "\(r.discrete)")
}
do {
    let r = Run()
    r.hold(.open, 1.0)
    check(r.discrete.isEmpty, "hand appearing already open does not play", "\(r.discrete)")
}
do {
    let r = Run()
    r.hold(.open, 0.5); r.transition(.open, .fist, seconds: 0.25); r.hold(.fist, 0.6)
    check(r.discrete == [.pause], "open → fist fires exactly one pause", "\(r.discrete)")
}
do {
    let r = Run()
    r.hold(.fist, 1.0)
    check(r.discrete.isEmpty, "hand appearing already closed does not pause", "\(r.discrete)")
}
do {
    let r = Run()
    r.hold(.fist, 0.5); r.transition(.fist, .open, seconds: 0.25, from: Vec2(0.3, 0.5), to: Vec2(0.7, 0.5)); r.hold(.open, 0.5, at: Vec2(0.7, 0.5))
    check(!r.discrete.contains(.play), "opening while moving sideways does not play", "\(r.discrete)")
    check(r.events.contains(.notSure(.transitionMovedSideways)) || r.discrete.isEmpty, "…and reports a near-miss or does nothing")
}
do {
    let r = Run()
    r.hold(.fist, 0.5); r.transition(.fist, .open, seconds: 1.6); r.hold(.open, 0.5)
    check(!r.discrete.contains(.play), "very slow opening does not play", "\(r.discrete)")
}

print("Pinch-seek & axis-lock state machine (9 required tests)")
// Test 1: Pinch + move right emits fast-forward seek steps and zero volume events
do {
    let r = Run()
    r.hold(.pinch, 0.3, at: Vec2(0.35, 0.5))
    r.move(.pinch, from: Vec2(0.35, 0.5), to: Vec2(0.55, 0.5), seconds: 0.7)
    r.hold(.open, 0.3, at: Vec2(0.55, 0.5))
    let seeks = r.events.compactMap { if case .seek(let d) = $0 { return d } else { return nil } }
    let volCount = r.events.filter { if case .volumeChanged = $0 { return true }; return $0 == .volumeBegan }.count
    check(!seeks.isEmpty && seeks.allSatisfy { $0 == .right } && volCount == 0,
          "1. Pinch + move right emits fast-forward seek steps and zero volume events", "seeks=\(seeks) vol=\(volCount)")
}
// Test 2: Pinch + move left emits rewind seek steps and zero volume events
do {
    let r = Run()
    r.hold(.pinch, 0.3, at: Vec2(0.65, 0.5))
    r.move(.pinch, from: Vec2(0.65, 0.5), to: Vec2(0.45, 0.5), seconds: 0.7)
    r.hold(.open, 0.3, at: Vec2(0.45, 0.5))
    let seeks = r.events.compactMap { if case .seek(let d) = $0 { return d } else { return nil } }
    let volCount = r.events.filter { if case .volumeChanged = $0 { return true }; return $0 == .volumeBegan }.count
    check(!seeks.isEmpty && seeks.allSatisfy { $0 == .left } && volCount == 0,
          "2. Pinch + move left emits rewind seek steps and zero volume events", "seeks=\(seeks) vol=\(volCount)")
}
// Test 3: Pinch + move up/down changes volume and emits zero seek events
do {
    let r = Run()
    r.hold(.pinch, 0.3, at: Vec2(0.5, 0.4))
    r.move(.pinch, from: Vec2(0.5, 0.4), to: Vec2(0.5, 0.7), seconds: 0.6)
    r.move(.pinch, from: Vec2(0.5, 0.7), to: Vec2(0.5, 0.45), seconds: 0.5)
    r.hold(.open, 0.3, at: Vec2(0.5, 0.45))
    let volEvents = r.events.compactMap { if case .volumeChanged(let d) = $0 { return d } else { return nil } }
    let seeks = r.events.filter { if case .seek = $0 { return true }; return false }
    check(r.count(.volumeBegan) == 1 && !volEvents.isEmpty && seeks.isEmpty,
          "3. Pinch + move up/down changes volume and emits zero seek events", "volCount=\(volEvents.count) seeks=\(seeks)")
}
// Test 4: Diagonal pinch movement inside the ambiguity ratio emits nothing until one axis dominates
do {
    let r = Run()
    r.hold(.pinch, 0.3, at: Vec2(0.4, 0.4))
    // Move strictly 45° diagonal (ratio = 1.0 < 1.4): must stay PinchEngaged and emit no seek/volume
    r.move(.pinch, from: Vec2(0.4, 0.4), to: Vec2(0.48, 0.48), seconds: 0.4)
    let stateMid = r.c.pinchState
    let emittedMid = r.events.filter {
        switch $0 { case .seek, .volumeBegan, .volumeChanged: return true; default: return false }
    }
    // Now continue purely horizontally so |dx| dominates |dy| (>= 1.4x)
    r.move(.pinch, from: Vec2(0.48, 0.48), to: Vec2(0.68, 0.48), seconds: 0.6)
    let lockedLater = (r.c.pinchState == .axisLockedHorizontal)
    let seeksLater = r.events.filter { $0 == .seek(.right) }.count
    check(stateMid == .pinchEngaged && emittedMid.isEmpty && lockedLater && seeksLater >= 1,
          "4. Diagonal pinch inside ambiguity ratio emits nothing until one axis dominates",
          "mid=\(stateMid) emittedMid=\(emittedMid) lockedLater=\(lockedLater) seeks=\(seeksLater)")
}
// Test 5: After horizontal lock, vertical movement does not change volume; after vertical lock, horizontal movement does not seek
do {
    let rH = Run()
    rH.hold(.pinch, 0.3, at: Vec2(0.35, 0.5))
    rH.move(.pinch, from: Vec2(0.35, 0.5), to: Vec2(0.50, 0.5), seconds: 0.4)   // locks horizontal
    rH.move(.pinch, from: Vec2(0.50, 0.5), to: Vec2(0.50, 0.80), seconds: 0.6)  // big vertical move while locked horizontal
    let volAfterH = rH.events.filter { if case .volumeChanged = $0 { return true }; return $0 == .volumeBegan }.count

    let rV = Run()
    rV.hold(.pinch, 0.3, at: Vec2(0.5, 0.35))
    rV.move(.pinch, from: Vec2(0.5, 0.35), to: Vec2(0.5, 0.55), seconds: 0.4)   // locks vertical
    rV.move(.pinch, from: Vec2(0.5, 0.55), to: Vec2(0.85, 0.55), seconds: 0.6)  // big horizontal move while locked vertical
    let seekAfterV = rV.events.filter { if case .seek = $0 { return true }; return false }.count

    check(rH.c.pinchState == .axisLockedHorizontal && volAfterH == 0 &&
          rV.c.pinchState == .axisLockedVertical && seekAfterV == 0,
          "5. Axis lock prevents cross-axis leakage (H ignores vertical; V ignores horizontal)",
          "H=\(rH.c.pinchState) volAfterH=\(volAfterH) V=\(rV.c.pinchState) seekAfterV=\(seekAfterV)")
}
// Test 6: Releasing and re-pinching resets axis lock and accumulator (clutching works)
do {
    let r = Run()
    // First pinch: lock horizontal and seek right
    r.hold(.pinch, 0.3, at: Vec2(0.35, 0.5))
    r.move(.pinch, from: Vec2(0.35, 0.5), to: Vec2(0.50, 0.5), seconds: 0.5)
    // Release pinch
    r.hold(.open, 0.35, at: Vec2(0.50, 0.5))
    let stateAfterRelease = r.c.pinchState
    // Re-pinch and move vertically -> must lock vertical cleanly!
    r.hold(.pinch, 0.3, at: Vec2(0.50, 0.40))
    r.move(.pinch, from: Vec2(0.50, 0.40), to: Vec2(0.50, 0.65), seconds: 0.5)
    let stateSecondPinch = r.c.pinchState
    let gotVol = r.events.contains { if case .volumeChanged = $0 { return true }; return false }
    check(stateAfterRelease == .noPinch && stateSecondPinch == .axisLockedVertical && gotVol && r.count(.pinchReleased) >= 1,
          "6. Releasing and re-pinching resets axis lock and accumulator (clutching works)",
          "afterRel=\(stateAfterRelease) second=\(stateSecondPinch) gotVol=\(gotVol)")
}
// Test 7: Open-hand swipe emits no seek; point left/right emits track skip only, never seek
do {
    let rSwipe = Run()
    rSwipe.hold(.open, 0.4, at: Vec2(0.25, 0.5))
    rSwipe.move(.open, from: Vec2(0.25, 0.5), to: Vec2(0.75, 0.5), seconds: 0.2)
    rSwipe.hold(.open, 0.3, at: Vec2(0.75, 0.5))
    rSwipe.move(.open, from: Vec2(0.75, 0.5), to: Vec2(0.25, 0.5), seconds: 0.2)
    let swipeSeeks = rSwipe.events.filter { if case .seek = $0 { return true }; return false }

    let rPoint = Run()
    rPoint.hold(.pointRight, 0.8)
    rPoint.hold(.open, 0.3)
    rPoint.hold(.pointLeft, 0.8)
    let pointSeeks = rPoint.events.filter { if case .seek = $0 { return true }; return false }
    let pointSkips = rPoint.events.filter { if case .trackSkip = $0 { return true }; return false }

    check(swipeSeeks.isEmpty && pointSeeks.isEmpty && pointSkips == [.trackSkip(.right), .trackSkip(.left)],
          "7. Open-hand swipe emits no seek; point left/right emits track skip only, never seek",
          "swipeSeeks=\(swipeSeeks) pointSeeks=\(pointSeeks) pointSkips=\(pointSkips)")
}
// Test 8: Widening/narrowing pinch without hand movement emits nothing
do {
    let r = Run()
    r.hold(.pinch, 0.3, at: Vec2(0.5, 0.5))
    // Vary thumb-tip distance without moving the palm centre
    for i in 0..<24 {
        var hf = SyntheticHand.frame(.pinch, center: Vec2(0.5, 0.5), t: r.t)
        let extra = (i % 2 == 0) ? 0.005 : 0.025
        if let idx = hf.joints[.indexTip] {
            hf.joints[.thumbTip] = idx + Vec2(-extra, -extra)
        }
        r.feed(hf)
    }
    let actions = r.events.filter {
        switch $0 { case .seek, .volumeChanged, .play, .pause, .trackSkip: return true; default: return false }
    }
    check(actions.isEmpty, "8. Widening/narrowing pinch without hand movement emits nothing", "\(actions)")
}
// Test 9: Mirroring — user's hand moving to user's right (+x after mirroring correction) fast-forwards, not rewinds
do {
    let r = Run()
    // After HandTracker's mirrorX = true correction, user's right is increasing x (0.35 -> 0.60)
    r.hold(.pinch, 0.3, at: Vec2(0.35, 0.5))
    r.move(.pinch, from: Vec2(0.35, 0.5), to: Vec2(0.60, 0.5), seconds: 0.7)
    let seeks = r.events.compactMap { if case .seek(let d) = $0 { return d } else { return nil } }
    check(!seeks.isEmpty && seeks.first == .right && !seeks.contains(.left),
          "9. Mirroring: hand moving to user's right fast-forwards (.right), not rewinds", "seeks=\(seeks)")
}

print("Point and hold (track skip)")
do {
    let r = Run()
    r.hold(.pointRight, 0.8)
    check(r.discrete == [.trackSkip(.right)], "point right held → next track (once)", "\(r.discrete)")
    check(r.events.contains { if case .holdProgress(.right, let p) = $0 { return p > 0.4 } else { return false } }, "hold progress is reported")
}
do {
    let r = Run()
    r.hold(.pointLeft, 0.8)
    check(r.discrete == [.trackSkip(.left)], "point left held → previous track", "\(r.discrete)")
}
do {
    let r = Run()
    r.hold(.pointRight, 0.2); r.hold(.open, 0.4)
    check(r.discrete.isEmpty && r.events.contains(.holdCancelled), "relaxing the point cancels the hold", "\(r.discrete)")
}

print("Pinch stillness check")
do {
    let r = Run()
    r.hold(.pinch, 0.3); r.hold(.pinch, 0.5)
    let total = r.events.reduce(0.0) { if case .volumeChanged(let d) = $1 { return $0 + abs(d) }; return $0 }
    check(total < 0.01, "a still pinch does not drift the volume", "total \(total)")
}

print("Two-finger scroll")
do {
    let r = Run()
    r.hold(.twoFinger, 0.3, at: Vec2(0.5, 0.7)); r.move(.twoFinger, from: Vec2(0.5, 0.7), to: Vec2(0.5, 0.4), seconds: 0.6); r.none(0.5)
    let sum = r.events.reduce(0.0) { if case .scrollChanged(let d) = $1 { return $0 + d }; return $0 }
    check(r.count(.scrollBegan) == 1 && r.count(.scrollEnded) == 1, "two fingers begin and end one scroll", "\(r.events.filter { $0 == .scrollBegan || $0 == .scrollEnded })")
    check(sum < -0.15, "moving down scrolls with a negative delta", "sum \(sum)")
    check(r.count(.volumeBegan) == 0, "two-finger is not mistaken for pinch")
}

print("Arbitration and hand loss")
do {
    let r = Run()
    r.hold(.open, 0.5); r.none(0.5)
    check(r.events.contains(.handLost) && r.c.state == .idle, "hand loss returns to idle")
    r.hold(.open, 0.5)
    check(r.discrete.isEmpty, "re-appearing open hand does not fire", "\(r.discrete)")
}
do {
    let r = Run()
    r.hold(.fist, 0.5); r.transition(.fist, .open, seconds: 0.2); r.hold(.open, 0.1); r.transition(.open, .fist, seconds: 0.2); r.hold(.fist, 0.5)
    check(r.discrete.first == .play && r.discrete.count <= 2, "cooldown limits rapid repeats", "\(r.discrete)")
}

print("Activation engine")
do {
    let e = ActivationEngine(shortcut: .rightOption, mode: .doublePressToggle, doublePressWindow: 0.35)
    var out: [ActivationOutput] = []
    out += e.handle(.modifierDown(.rightOption), at: 0.00)
    out += e.handle(.modifierUp(.rightOption), at: 0.08)
    out += e.handle(.modifierDown(.rightOption), at: 0.20)
    out += e.handle(.modifierUp(.rightOption), at: 0.28)
    check(out == [.toggle], "double-tap Right Option toggles", "\(out)")
}
do {
    let e = ActivationEngine(shortcut: .rightOption, mode: .doublePressToggle, doublePressWindow: 0.35)
    var out: [ActivationOutput] = []
    out += e.handle(.modifierDown(.rightOption), at: 0.00)
    out += e.handle(.keyDown(0, isRepeat: false), at: 0.05)
    out += e.handle(.keyUp(0), at: 0.07)
    out += e.handle(.modifierUp(.rightOption), at: 0.10)
    out += e.handle(.modifierDown(.rightOption), at: 0.20)
    out += e.handle(.modifierUp(.rightOption), at: 0.28)
    check(out.isEmpty, "using Right Option as a modifier does not count as a tap", "\(out)")
}
do {
    let e = ActivationEngine(shortcut: .rightOption, mode: .doublePressToggle, doublePressWindow: 0.35)
    var out: [ActivationOutput] = []
    out += e.handle(.modifierDown(.leftOption), at: 0.00)
    out += e.handle(.modifierUp(.leftOption), at: 0.08)
    out += e.handle(.modifierDown(.leftOption), at: 0.20)
    out += e.handle(.modifierUp(.leftOption), at: 0.28)
    check(out.isEmpty, "left Option does not trigger a Right Option shortcut", "\(out)")
}
do {
    let e = ActivationEngine(shortcut: .rightOption, mode: .doublePressToggle, doublePressWindow: 0.35)
    var out: [ActivationOutput] = []
    out += e.handle(.modifierDown(.rightOption), at: 0.00)
    out += e.handle(.modifierUp(.rightOption), at: 0.08)
    out += e.handle(.modifierDown(.rightOption), at: 0.90)
    out += e.handle(.modifierUp(.rightOption), at: 0.98)
    check(out.isEmpty, "two slow taps do not toggle", "\(out)")
}
do {
    let sc = RecordedShortcut(keyCode: 5 /* G */, modifiers: [.leftControl, .leftOption])
    let e = ActivationEngine(shortcut: sc, mode: .hold, doublePressWindow: 0.35)
    var out: [ActivationOutput] = []
    out += e.handle(.modifierDown(.leftControl), at: 0)
    out += e.handle(.modifierDown(.rightOption), at: 0.01)   // categories match on either side for combos
    out += e.handle(.keyDown(5, isRepeat: false), at: 0.05)
    out += e.handle(.keyDown(5, isRepeat: true), at: 0.5)
    out += e.handle(.keyUp(5), at: 1.0)
    check(out == [.holdBegan, .holdEnded], "hold ⌃⌥G begins and ends", "\(out)")
}
do {
    let sc = RecordedShortcut(keyCode: 5, modifiers: [.leftControl, .leftOption])
    let e = ActivationEngine(shortcut: sc, mode: .toggle, doublePressWindow: 0.35)
    var out: [ActivationOutput] = []
    out += e.handle(.keyDown(5, isRepeat: false), at: 0)   // G without modifiers
    out += e.handle(.keyUp(5), at: 0.05)
    out += e.handle(.modifierDown(.leftControl), at: 0.1)
    out += e.handle(.modifierDown(.leftOption), at: 0.11)
    out += e.handle(.keyDown(5, isRepeat: false), at: 0.2)
    out += e.handle(.keyUp(5), at: 0.25)
    check(out == [.toggle], "toggle fires only with the right modifiers", "\(out)")
}
do {
    let e = ActivationEngine(shortcut: .rightOption, mode: .hold, doublePressWindow: 0.35)
    var out: [ActivationOutput] = []
    out += e.handle(.modifierDown(.rightOption), at: 0)
    out += e.handle(.modifierUp(.rightOption), at: 2.0)
    check(out == [.holdBegan, .holdEnded], "hold Right Option", "\(out)")
    check(RecordedShortcut(keyCode: 5, modifiers: [.leftControl, .leftOption]).availability(of: .doublePressToggle).allowed == false,
          "double-press disabled for a combination")
}

print("Offline replay evaluator (synthetic logic tests — NOT real-world reliability evidence)")
do {
    func makeRecordedFrames(_ frames: [HandFrame?]) -> [RecordedFrame] {
        var out: [RecordedFrame] = []
        var t = 0.0
        for f in frames {
            out.append(RecordedFrame(
                timestamp: t,
                joints: f?.joints ?? [:],
                jointConfidences: f?.jointConfidences ?? [:],
                overallConfidence: f?.confidence ?? 0,
                handScale: f?.scale ?? 0,
                chirality: f?.chirality ?? .unknown,
                brightness: 0.5,
                classifierState: .idle,
                emittedEvents: []
            ))
            t += dt
        }
        return out
    }

    func playFrames() -> [HandFrame?] {
        var f: [HandFrame?] = []; var t = 0.0
        for _ in 0..<15 { f.append(SyntheticHand.frame(.fist, center: Vec2(0.5, 0.5), t: t)); t += dt }
        for i in 0...8 { f.append(SyntheticHand.blend(.fist, .open, Double(i) / 8.0, center: Vec2(0.5, 0.5), t: t)); t += dt }
        for _ in 0..<18 { f.append(SyntheticHand.frame(.open, center: Vec2(0.5, 0.5), t: t)); t += dt }
        return f
    }

    func pinchSeekRightFrames() -> [HandFrame?] {
        var f: [HandFrame?] = []; var t = 0.0
        for _ in 0..<10 { f.append(SyntheticHand.frame(.pinch, center: Vec2(0.35, 0.5), t: t)); t += dt }
        for i in 0...18 { f.append(SyntheticHand.frame(.pinch, center: Vec2(0.35, 0.5).lerp(to: Vec2(0.58, 0.5), Double(i) / 18.0), t: t)); t += dt }
        for _ in 0..<8 { f.append(SyntheticHand.frame(.open, center: Vec2(0.58, 0.5), t: t)); t += dt }
        return f
    }

    func idleNegativeFrames(seconds: Double) -> [HandFrame?] {
        var f: [HandFrame?] = []; var t = 0.0
        for _ in 0..<Int(seconds / dt) { f.append(SyntheticHand.frame(.open, center: Vec2(0.5, 0.5), t: t)); t += dt }
        return f
    }

    // 1. JSON round-trip check
    let playRec = LandmarkRecording(sessionId: "synth-s1", label: .play, notes: "synthetic", frames: makeRecordedFrames(playFrames()))
    let encoded = try! JSONEncoder().encode(playRec)
    let decoded = try! JSONDecoder().decode(LandmarkRecording.self, from: encoded)
    check(decoded.frames.count == playRec.frames.count && decoded.label == .play && decoded.formatVersion == 1,
          "LandmarkRecording JSON round-trip preserves frames and metadata")

    // 2. Evaluator correctness: 1 true play, 1 mislabelled play (actually pinch-seek right -> confusion!), 1 negative clip with 0 false activations, 1 negative clip with 1 false activation
    let wrongRec = LandmarkRecording(sessionId: "synth-s1", label: .play, frames: makeRecordedFrames(pinchSeekRightFrames()))
    let negClean = LandmarkRecording(sessionId: "synth-s1", label: .none, frames: makeRecordedFrames(idleNegativeFrames(seconds: 30)))
    let negFalse = LandmarkRecording(sessionId: "synth-s1", label: .none, frames: makeRecordedFrames(playFrames()))

    let report = ReplayEvaluator(thresholds: .default).evaluate([playRec, wrongRec, negClean, negFalse])
    let playMetrics = report.perGesture.first { $0.label == .play }
    check(playMetrics?.total == 2 && playMetrics?.successes == 1 && playMetrics?.wrongGesture == 1,
          "evaluator counts play success and wrong-gesture confusion accurately", "\(String(describing: playMetrics))")
    check(playMetrics?.medianLatencyMs != nil, "evaluator measures discrete gesture latency")
    let transVsSwipe = report.confusionPairs.first { $0.name == "Open/Close Transition vs Swipe" }
    check(transVsSwipe?.count == 1, "evaluator flags open/close vs swipe confusion pair", "\(String(describing: transVsSwipe))")
    check(report.negatives.recordingCount == 2 && report.negatives.falseActivations == 1,
          "evaluator counts negative false activations", "\(report.negatives)")
    check((report.negatives.falseActivationsPer10Min ?? 0) > 0, "evaluator computes false activations per 10 min")
    check(report.formatText().contains("Named Confusion Pairs:"), "evaluator formats human-readable report")
}

print("Phase 1: Normalisation, mirroring, quality gate, enrollment storage, and kNN rejection (synthetic logic tests)")
do {
    // 1. Translation & scale invariance
    let fA = SyntheticHand.frame(.pinch, center: Vec2(0.25, 0.35), scale: 0.09, t: 0)
    let fB = SyntheticHand.frame(.pinch, center: Vec2(0.75, 0.65), scale: 0.22, t: 0)
    let vA = LandmarkNormalizer.poseFeatureVector(from: fA)!
    let vB = LandmarkNormalizer.poseFeatureVector(from: fB)!
    check(LandmarkNormalizer.euclideanDistance(vA, vB) < 1e-6,
          "normalisation is invariant to translation and hand scale")

    // 2. Mirroring / direction separation: pointLeft vs pointRight must stay clearly separated
    let pLeft = SyntheticHand.frame(.pointLeft, center: Vec2(0.5, 0.5), t: 0)
    let pRight = SyntheticHand.frame(.pointRight, center: Vec2(0.5, 0.5), t: 0)
    let dLR = LandmarkNormalizer.euclideanDistance(
        LandmarkNormalizer.poseFeatureVector(from: pLeft)!,
        LandmarkNormalizer.poseFeatureVector(from: pRight)!
    )
    check(dLR > 2.5, "normalised features clearly separate pointLeft and pointRight", "dist=\(dLR)")

    // 3. Quality gate checks
    let good = SyntheticHand.frame(.open, center: Vec2(0.5, 0.5), scale: 0.14, t: 0)
    check(EnrollmentQualityGate.validate(hand: good, brightness: 0.5, thresholds: .default) == .accepted,
          "quality gate accepts clean centered hand")
    let tooClose = SyntheticHand.frame(.open, center: Vec2(0.5, 0.5), scale: 0.38, t: 0)
    if case .rejected(let r) = EnrollmentQualityGate.validate(hand: tooClose, brightness: 0.5, thresholds: .default) {
        check(r.lowercased().contains("close"), "quality gate rejects too-close hand with specific message", r)
    } else { check(false, "quality gate should reject too-close hand") }
    let tooFar = SyntheticHand.frame(.open, center: Vec2(0.5, 0.5), scale: 0.04, t: 0)
    if case .rejected(let r) = EnrollmentQualityGate.validate(hand: tooFar, brightness: 0.5, thresholds: .default) {
        check(r.lowercased().contains("closer"), "quality gate rejects too-far hand with specific message", r)
    } else { check(false, "quality gate should reject too-far hand") }
    var noThumb = good; noThumb.joints.removeValue(forKey: .thumbTip)
    if case .rejected(let r) = EnrollmentQualityGate.validate(hand: noThumb, brightness: 0.5, thresholds: .default) {
        check(r.lowercased().contains("thumb"), "quality gate rejects hidden thumb with specific message", r)
    } else { check(false, "quality gate should reject hidden thumb") }

    // 4. Build synthetic enrollment profile with all poses + explicit "none" class
    var samples: [EnrollmentSample] = []
    let classes: [(GestureLabel, HandPose)] = [
        (.play, .open), (.pause, .fist), (.volume, .pinch),
        (.scroll, .twoFinger), (.pointLeft, .pointLeft), (.pointRight, .pointRight), (.none, .unknown)
    ]
    for (lbl, pose) in classes {
        for j in 0..<3 {
            let hf = SyntheticHand.frame(pose, center: Vec2(0.45 + Double(j) * 0.05, 0.5), scale: 0.12, t: Double(j) * dt)
            let vec = LandmarkNormalizer.poseFeatureVector(from: hf)!
            samples.append(EnrollmentSample(label: lbl, poseClass: pose, variation: .normal, featureVector: vec, frames: []))
        }
    }
    let profile = EnrollmentProfile(mirrorX: true, samples: samples)

    // 5. Enrollment JSON persistence & deletion round-trip
    let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("rocky_enroll_test_\(UUID().uuidString).json")
    let data = try! JSONEncoder().encode(profile)
    try! data.write(to: tmpURL)
    let loaded = try! JSONDecoder().decode(EnrollmentProfile.self, from: Data(contentsOf: tmpURL))
    check(loaded.samples.count == profile.samples.count && loaded.isUsable, "enrollment profile saves and loads cleanly")
    try! FileManager.default.removeItem(at: tmpURL)
    check(!FileManager.default.fileExists(atPath: tmpURL.path), "enrollment profile deletion removes file completely")

    // 6. kNN classification + rejection behavior
    let knn = PersonalPoseClassifier(profile: loaded, thresholds: .default)
    check(knn.classify(SyntheticHand.frame(.pinch, center: Vec2(0.5, 0.5), t: 0)).pose == .pinch,
          "kNN classifies enrolled pinch accurately")
    check(knn.classify(SyntheticHand.frame(.pointLeft, center: Vec2(0.5, 0.5), t: 0)).pose == .pointLeft,
          "kNN classifies enrolled pointLeft accurately")

    // Explicit "none" class wins
    let noneMatch = knn.classify(SyntheticHand.frame(.unknown, center: Vec2(0.5, 0.5), t: 0))
    check(noneMatch.pose == .unknown && (noneMatch.rejectedReason?.contains("none") == true),
          "kNN allows explicit none class to win", "\(noneMatch)")

    // Far out-of-distribution sample rejected by distance threshold
    var strictT = GestureThresholds.default
    strictT.knnMaxDistance = 0.05
    let strictKNN = PersonalPoseClassifier(profile: loaded, thresholds: strictT)
    let blended = SyntheticHand.blend(.open, .fist, 0.5, center: Vec2(0.5, 0.5), t: 0)
    let farMatch = strictKNN.classify(blended)
    check(farMatch.pose == .unknown && (farMatch.rejectedReason?.contains("far") == true),
          "kNN rejects far samples as none/not sure", "\(farMatch)")

    // Low-margin ambiguous sample rejected
    var marginT = GestureThresholds.default
    marginT.knnK = 2
    marginT.knnMaxDistance = 100
    marginT.knnMinMargin = 0.5
    let twoClassProfile = EnrollmentProfile(samples: [
        EnrollmentSample(label: .play, poseClass: .open, variation: .normal,
                         featureVector: LandmarkNormalizer.poseFeatureVector(from: SyntheticHand.frame(.open, center: Vec2(0.5, 0.5), t: 0))!, frames: []),
        EnrollmentSample(label: .pause, poseClass: .fist, variation: .normal,
                         featureVector: LandmarkNormalizer.poseFeatureVector(from: SyntheticHand.frame(.fist, center: Vec2(0.5, 0.5), t: 0))!, frames: []),
    ])
    let marginKNN = PersonalPoseClassifier(profile: twoClassProfile, thresholds: marginT)
    let ambigMatch = marginKNN.classify(blended)
    check(ambigMatch.pose == .unknown && (ambigMatch.rejectedReason?.contains("margin") == true),
          "kNN rejects low-margin ambiguous samples as none/not sure", "\(ambigMatch)")

    // 7. GestureClassifier in Personal mode fires play transition through existing state machine
    let personalClassifier = GestureClassifier(thresholds: .default, personalProfile: loaded)
    var pt = 0.0
    var pEvents: [GestureEvent] = []
    for _ in 0..<15 { pEvents += personalClassifier.process(SyntheticHand.frame(.fist, center: Vec2(0.5, 0.5), t: pt), time: pt); pt += dt }
    for i in 0...8 { pEvents += personalClassifier.process(SyntheticHand.blend(.fist, .open, Double(i) / 8.0, center: Vec2(0.5, 0.5), t: pt), time: pt); pt += dt }
    for _ in 0..<15 { pEvents += personalClassifier.process(SyntheticHand.frame(.open, center: Vec2(0.5, 0.5), t: pt), time: pt); pt += dt }
    check(pEvents.filter(\.isDiscreteAction) == [.play],
          "Personal-mode GestureClassifier fires play through existing state machine", "\(pEvents.filter(\.isDiscreteAction))")
}

print("\n\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
