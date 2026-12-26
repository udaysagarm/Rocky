import Foundation

/// Per-gesture evaluation summary produced by `ReplayEvaluator`.
public struct GestureMetrics: Codable, Equatable {
    public var label: GestureLabel
    public var total: Int
    public var successes: Int
    public var misses: Int
    public var wrongGesture: Int
    public var extraTriggers: Int
    public var successRate: Double
    public var medianLatencyMs: Double?
    public var worstLatencyMs: Double?
}

public struct ConfusionPairMetrics: Codable, Equatable {
    public var name: String
    public var count: Int
    public var detail: String
}

public struct NegativeMetrics: Codable, Equatable {
    public var recordingCount: Int
    public var totalDurationSeconds: Double
    public var falseActivations: Int
    public var falseActivationsPer10Min: Double?
    public var falseByGesture: [String: Int]
}

public struct EvaluationReport: Codable {
    public var totalRecordings: Int
    public var sessions: [String]
    public var perGesture: [GestureMetrics]
    /// confusion[expected.rawValue][predicted] = count (predicted is a GestureLabel.rawValue or "miss")
    public var confusionMatrix: [String: [String: Int]]
    public var confusionPairs: [ConfusionPairMetrics]
    public var negatives: NegativeMetrics
    public var overallDiscreteSuccessRate: Double?

    public func formatText() -> String {
        var out: [String] = []
        out.append("Rocky Offline Replay Evaluation")
        out.append("===============================")
        out.append("Recordings: \(totalRecordings)   Sessions: \(sessions.isEmpty ? "none" : sessions.joined(separator: ", "))")
        if totalRecordings == 0 {
            out.append("No recordings found — real-hand metrics are unmeasured.")
            return out.joined(separator: "\n")
        }

        func padL(_ s: String, _ w: Int) -> String { s.count >= w ? s : s + String(repeating: " ", count: w - s.count) }
        func padR(_ s: String, _ w: Int) -> String { s.count >= w ? s : String(repeating: " ", count: w - s.count) + s }

        out.append("")
        out.append("Per-Gesture Results:")
        out.append("\(padL("Gesture", 12)) \(padR("Total", 5)) \(padR("Pass", 5)) \(padR("Miss", 5)) \(padR("Wrong", 5)) \(padR("Rate", 8)) \(padR("MedLat(ms)", 10)) \(padR("MaxLat(ms)", 10))")
        for m in perGesture where !m.label.isNegative {
            let rateStr = m.total > 0 ? String(format: "%.1f%%", m.successRate * 100) : "n/a"
            let medStr = m.medianLatencyMs.map { String(format: "%.0f", $0) } ?? "n/a"
            let maxStr = m.worstLatencyMs.map { String(format: "%.0f", $0) } ?? "n/a"
            out.append("\(padL(m.label.shortName, 12)) \(padR("\(m.total)", 5)) \(padR("\(m.successes)", 5)) \(padR("\(m.misses)", 5)) \(padR("\(m.wrongGesture)", 5)) \(padR(rateStr, 8)) \(padR(medStr, 10)) \(padR(maxStr, 10))")
        }

        if let overall = overallDiscreteSuccessRate {
            out.append(String(format: "Overall discrete gesture success: %.1f%% (target: >= 95.0%%)", overall * 100))
        }

        out.append("")
        out.append("Negative / None Recordings (False Activations):")
        if negatives.recordingCount == 0 {
            out.append("  No negative recordings in dataset (false-activation rate unmeasured).")
        } else {
            let mins = negatives.totalDurationSeconds / 60.0
            let rate = negatives.falseActivationsPer10Min.map { String(format: "%.2f / 10 min", $0) } ?? "n/a"
            out.append(String(format: "  Clips: %d   Duration: %.1f s (%.2f min)   False activations: %d   Rate: %@ (target: < 1.00 / 10 min)",
                              negatives.recordingCount, negatives.totalDurationSeconds, mins, negatives.falseActivations, rate))
            if !negatives.falseByGesture.isEmpty {
                let breakdown = negatives.falseByGesture.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
                out.append("  Breakdown: \(breakdown)")
            }
        }

        out.append("")
        out.append("Named Confusion Pairs:")
        for cp in confusionPairs {
            out.append("  - \(cp.name): \(cp.count) (\(cp.detail))")
        }

        out.append("")
        out.append("Confusion Matrix (rows = expected, cols = first predicted):")
        let cols: [String] = GestureLabel.allCases.filter { !$0.isNegative }.map(\.shortName) + ["miss"]
        let colKeys: [String] = GestureLabel.allCases.filter { !$0.isNegative }.map(\.rawValue) + ["miss"]
        out.append("  " + padL("exp\\pred", 9) + cols.map { padR($0, 7) }.joined())
        for expected in GestureLabel.allCases where !expected.isNegative {
            let row = confusionMatrix[expected.rawValue] ?? [:]
            let cells = colKeys.map { padR("\(row[$0] ?? 0)", 7) }.joined()
            out.append("  " + padL(expected.shortName, 9) + cells)
        }

        return out.joined(separator: "\n")
    }
}

/// Offline replay evaluator (Phase 0): runs recorded landmark sequences through `GestureClassifier`
/// without a camera and reports per-gesture success, confusion matrix, false activations, and latency.
public struct ReplayEvaluator {
    public var thresholds: GestureThresholds
    public var personalProfile: EnrollmentProfile?

    public init(thresholds: GestureThresholds = .default, personalProfile: EnrollmentProfile? = nil) {
        self.thresholds = thresholds
        self.personalProfile = personalProfile
    }

    public func evaluate(_ recordings: [LandmarkRecording]) -> EvaluationReport {
        let sessions = Array(Set(recordings.map(\.sessionId))).sorted()
        var confusion: [String: [String: Int]] = [:]

        var counts: [GestureLabel: (total: Int, pass: Int, miss: Int, wrong: Int, extra: Int, latenciesMs: [Double])] = [:]
        for g in GestureLabel.allCases { counts[g] = (0, 0, 0, 0, 0, []) }

        var negClips = 0
        var negDuration = 0.0
        var negFalseTotal = 0
        var negFalseByGesture: [String: Int] = [:]

        for rec in recordings {
            let result = replayOne(rec)
            if rec.label.isNegative {
                negClips += 1
                negDuration += rec.durationSeconds
                negFalseTotal += result.activations.count
                for act in result.activations {
                    negFalseByGesture[act.label.rawValue, default: 0] += 1
                }
                continue
            }

            var c = counts[rec.label]!
            c.total += 1
            if result.activations.isEmpty {
                c.miss += 1
                confusion[rec.label.rawValue, default: [:]]["miss", default: 0] += 1
            } else {
                let first = result.activations[0]
                confusion[rec.label.rawValue, default: [:]][first.label.rawValue, default: 0] += 1
                if first.label == rec.label {
                    c.pass += 1
                    if let lat = result.completionLatencyMs {
                        c.latenciesMs.append(lat)
                    }
                    if result.activations.count > 1 {
                        c.extra += (result.activations.count - 1)
                    }
                } else {
                    c.wrong += 1
                }
            }
            counts[rec.label] = c
        }

        var perGesture: [GestureMetrics] = []
        var discreteTotal = 0
        var discretePass = 0

        for g in GestureLabel.allCases where !g.isNegative {
            let c = counts[g]!
            let rate = c.total > 0 ? Double(c.pass) / Double(c.total) : 0
            let sortedLat = c.latenciesMs.sorted()
            let med: Double? = sortedLat.isEmpty ? nil : sortedLat[sortedLat.count / 2]
            let worst: Double? = sortedLat.last
            perGesture.append(GestureMetrics(
                label: g,
                total: c.total,
                successes: c.pass,
                misses: c.miss,
                wrongGesture: c.wrong,
                extraTriggers: c.extra,
                successRate: rate,
                medianLatencyMs: med,
                worstLatencyMs: worst
            ))
            if g.isDiscrete {
                discreteTotal += c.total
                discretePass += c.pass
            }
        }

        // Named confusion pairs from spec
        func pairCount(_ a: [GestureLabel], _ b: [GestureLabel]) -> (Int, String) {
            var ab = 0, ba = 0
            for x in a { for y in b { ab += confusion[x.rawValue]?[y.rawValue] ?? 0 } }
            for x in b { for y in a { ba += confusion[x.rawValue]?[y.rawValue] ?? 0 } }
            let aName = a.map(\.shortName).joined(separator: "/")
            let bName = b.map(\.shortName).joined(separator: "/")
            return (ab + ba, "\(aName)→\(bName): \(ab), \(bName)→\(aName): \(ba)")
        }

        let p1 = pairCount([.volume], [.pause])
        let p2 = pairCount([.volume], [.scroll])
        let p3 = pairCount([.pointLeft, .pointRight], [.swipeLeft, .swipeRight])
        let p4 = pairCount([.play, .pause], [.swipeLeft, .swipeRight])

        let pairs: [ConfusionPairMetrics] = [
            ConfusionPairMetrics(name: "Pinch vs Fist", count: p1.0, detail: p1.1),
            ConfusionPairMetrics(name: "Pinch vs Two-Finger Scroll", count: p2.0, detail: p2.1),
            ConfusionPairMetrics(name: "Point vs Swipe", count: p3.0, detail: p3.1),
            ConfusionPairMetrics(name: "Open/Close Transition vs Swipe", count: p4.0, detail: p4.1),
        ]

        let falsePer10Min: Double? = negDuration > 0 ? (Double(negFalseTotal) / (negDuration / 600.0)) : nil
        let negatives = NegativeMetrics(
            recordingCount: negClips,
            totalDurationSeconds: negDuration,
            falseActivations: negFalseTotal,
            falseActivationsPer10Min: falsePer10Min,
            falseByGesture: negFalseByGesture
        )

        let overallDiscrete: Double? = discreteTotal > 0 ? Double(discretePass) / Double(discreteTotal) : nil

        return EvaluationReport(
            totalRecordings: recordings.count,
            sessions: sessions,
            perGesture: perGesture,
            confusionMatrix: confusion,
            confusionPairs: pairs,
            negatives: negatives,
            overallDiscreteSuccessRate: overallDiscrete
        )
    }

    private struct ReplayResult {
        var activations: [(label: GestureLabel, time: Double)]
        var completionLatencyMs: Double?
    }

    private func replayOne(_ rec: LandmarkRecording) -> ReplayResult {
        let classifier = GestureClassifier(thresholds: thresholds, personalProfile: personalProfile)
        var activations: [(label: GestureLabel, time: Double)] = []
        var firstTargetPoseTime: Double?
        var holdStartTime: Double?
        var peakSwipeSpeedTime: Double?
        var peakSwipeSpeed: Double = 0

        for rf in rec.frames {
            let events = classifier.process(rf.asHandFrame(), time: rf.timestamp)

            // Track kinematic completion timestamps for latency estimation
            if let f = classifier.lastFeatures {
                switch rec.label {
                case .play:
                    if f.pose == .open && firstTargetPoseTime == nil && classifier.state != .openHand {
                        firstTargetPoseTime = rf.timestamp
                    }
                case .pause:
                    if f.pose == .fist && firstTargetPoseTime == nil && classifier.state != .closedHand {
                        firstTargetPoseTime = rf.timestamp
                    }
                case .swipeLeft, .swipeRight:
                    let spd = abs(f.velocity.x)
                    if spd > peakSwipeSpeed {
                        peakSwipeSpeed = spd
                        peakSwipeSpeedTime = rf.timestamp
                    }
                case .pointLeft, .pointRight:
                    if holdStartTime == nil, f.pose == (rec.label == .pointRight ? .pointRight : .pointLeft) {
                        holdStartTime = rf.timestamp
                    }
                default:
                    break
                }
            }

            for ev in events {
                if let mapped = mapActivation(ev) {
                    activations.append((mapped, rf.timestamp))
                }
            }
        }

        // Compute latency from kinematic completion to first matching emitted event
        var latencyMs: Double? = nil
        if let first = activations.first, first.label == rec.label {
            switch rec.label {
            case .play, .pause:
                if let comp = firstTargetPoseTime {
                    latencyMs = max(0, (first.time - comp) * 1000.0)
                }
            case .swipeLeft, .swipeRight:
                if let peak = peakSwipeSpeedTime {
                    latencyMs = max(0, (first.time - peak) * 1000.0)
                }
            case .pointLeft, .pointRight:
                if let hs = holdStartTime {
                    let targetCompletion = hs + thresholds.pointHoldDuration
                    latencyMs = max(0, (first.time - targetCompletion) * 1000.0)
                }
            default:
                break
            }
        }

        return ReplayResult(activations: activations, completionLatencyMs: latencyMs)
    }

    private func mapActivation(_ ev: GestureEvent) -> GestureLabel? {
        switch ev {
        case .play: return .play
        case .pause: return .pause
        case .seek(.left): return .swipeLeft
        case .seek(.right): return .swipeRight
        case .trackSkip(.left): return .pointLeft
        case .trackSkip(.right): return .pointRight
        case .volumeBegan: return .volume
        case .scrollBegan: return .scroll
        default: return nil
        }
    }
}
