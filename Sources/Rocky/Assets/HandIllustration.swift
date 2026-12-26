import SwiftUI
import RockyCore

/// Simple, friendly vector hand illustration (spec §5.1, §5.2).
/// Finger positions are drawn unambiguously: extended fingers are tall rounded capsules,
/// curled fingers are compact knuckles folded into the palm, and the thumb's angle/contact
/// is explicitly drawn so the user never confuses pinch, fist, point, and two-finger scroll.
struct VectorHandView: View {
    var pose: HandPose
    var filled: Bool = true
    var accent: Color = .accentColor
    var size: CGFloat = 64

    var body: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            let cx = sz.width / 2
            let cy = sz.height / 2
            let strokeWidth = max(1.8, s * 0.042)
            let fillCol = filled ? accent.opacity(0.18) : Color.clear
            let strokeCol = accent

            ctx.translateBy(x: cx, y: cy)
            if pose == .pointRight {
                ctx.rotate(by: .degrees(90))
            } else if pose == .pointLeft {
                ctx.rotate(by: .degrees(-90))
            }

            // Palm rounded rectangle
            let palmW = s * 0.44
            let palmH = s * 0.34
            let palmY = s * 0.08
            let palmRect = CGRect(x: -palmW / 2, y: palmY - palmH / 2, width: palmW, height: palmH)
            let palmPath = Path(roundedRect: palmRect, cornerRadius: s * 0.12)

            // Finger configuration: [index, middle, ring, little]
            let extended: [Bool]
            switch pose {
            case .open: extended = [true, true, true, true]
            case .fist: extended = [false, false, false, false]
            case .pinch: extended = [false, true, true, true]   // index curves to thumb, others relaxed/up
            case .twoFinger: extended = [true, true, false, false]
            case .pointLeft, .pointRight, .pointOther: extended = [true, false, false, false]
            case .unknown: extended = [true, true, true, true]
            }

            let fingerXs: [CGFloat] = [-0.165, -0.055, 0.055, 0.165].map { $0 * s }
            let fingerLens: [CGFloat] = [0.34, 0.39, 0.35, 0.27].map { $0 * s }
            let fingerW = s * 0.095

            // Draw fingers first so palm overlaps bases cleanly
            for i in 0..<4 {
                let fx = fingerXs[i]
                if pose == .pinch && i == 0 {
                    // Curved index finger meeting thumb tip on the left
                    var p = Path()
                    p.move(to: CGPoint(x: fx, y: palmRect.minY + s * 0.03))
                    p.addQuadCurve(
                        to: CGPoint(x: -s * 0.25, y: -s * 0.10),
                        control: CGPoint(x: -s * 0.20, y: -s * 0.24)
                    )
                    ctx.stroke(p, with: .color(strokeCol), style: StrokeStyle(lineWidth: fingerW * 0.88, lineCap: .round))
                    if filled {
                        ctx.stroke(p, with: .color(accent.opacity(0.28)), style: StrokeStyle(lineWidth: fingerW * 0.45, lineCap: .round))
                    }
                    continue
                }

                if extended[i] {
                    let h = fingerLens[i]
                    let r = CGRect(x: fx - fingerW / 2, y: palmRect.minY - h + s * 0.05, width: fingerW, height: h)
                    let fp = Path(roundedRect: r, cornerRadius: fingerW / 2)
                    if filled { ctx.fill(fp, with: .color(fillCol)) }
                    ctx.stroke(fp, with: .color(strokeCol), lineWidth: strokeWidth)
                } else {
                    // Curled finger knuckle tucked on top of palm
                    let kh = s * 0.13
                    let r = CGRect(x: fx - fingerW / 2, y: palmRect.minY - kh * 0.35, width: fingerW, height: kh)
                    let fp = Path(roundedRect: r, cornerRadius: fingerW / 2)
                    if filled { ctx.fill(fp, with: .color(fillCol)) }
                    ctx.stroke(fp, with: .color(strokeCol), lineWidth: strokeWidth)
                }
            }

            // Palm
            if filled { ctx.fill(palmPath, with: .color(fillCol)) }
            ctx.stroke(palmPath, with: .color(strokeCol), lineWidth: strokeWidth)

            // Thumb
            let thumbW = s * 0.095
            switch pose {
            case .open, .unknown:
                var tp = Path()
                tp.move(to: CGPoint(x: palmRect.minX + s * 0.03, y: palmRect.midY + s * 0.04))
                tp.addLine(to: CGPoint(x: palmRect.minX - s * 0.16, y: palmRect.minY - s * 0.02))
                ctx.stroke(tp, with: .color(strokeCol), style: StrokeStyle(lineWidth: thumbW * 0.9, lineCap: .round))
                if filled {
                    ctx.stroke(tp, with: .color(accent.opacity(0.28)), style: StrokeStyle(lineWidth: thumbW * 0.45, lineCap: .round))
                }
            case .pinch:
                var tp = Path()
                tp.move(to: CGPoint(x: palmRect.minX + s * 0.03, y: palmRect.midY + s * 0.05))
                tp.addQuadCurve(
                    to: CGPoint(x: -s * 0.25, y: -s * 0.07),
                    control: CGPoint(x: -s * 0.34, y: s * 0.05)
                )
                ctx.stroke(tp, with: .color(strokeCol), style: StrokeStyle(lineWidth: thumbW * 0.9, lineCap: .round))
                // Highlight contact dot
                let dot = Path(ellipseIn: CGRect(x: -s * 0.29, y: -s * 0.13, width: s * 0.09, height: s * 0.09))
                ctx.fill(dot, with: .color(strokeCol))
            case .fist, .twoFinger, .pointLeft, .pointRight, .pointOther:
                // Thumb tucked across front of palm
                let tr = CGRect(x: palmRect.minX - s * 0.02, y: palmRect.minY + s * 0.08, width: s * 0.24, height: thumbW)
                let tp = Path(roundedRect: tr, cornerRadius: thumbW / 2)
                if filled { ctx.fill(tp, with: .color(accent.opacity(0.24))) }
                ctx.stroke(tp, with: .color(strokeCol), lineWidth: strokeWidth)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The six gesture lessons in spec §3 / §4 order.
enum GestureLesson: String, CaseIterable, Identifiable {
    case play, pause, volume, seek, trackSkip, scroll
    var id: String { rawValue }

    var title: String {
        switch self {
        case .play: return "Play"
        case .pause: return "Pause"
        case .volume: return "Volume"
        case .seek: return "Rewind & Fast-Forward"
        case .trackSkip: return "Previous & Next Track"
        case .scroll: return "Two-Finger Scroll"
        }
    }

    var instruction: String {
        switch self {
        case .play: return "Start with a closed hand, then open it without moving sideways."
        case .pause: return "Start with an open hand, then close all four fingers into a fist."
        case .volume: return "Pinch your thumb and index finger together, then move your hand up or down."
        case .seek: return "Pinch your thumb and index finger together, then move your pinched hand right to fast-forward or left to rewind. Moving up/down instead locks to volume."
        case .trackSkip: return "Point your index finger sideways (left or right) and hold briefly until the ring fills."
        case .scroll: return "Hold your index and middle fingers up together and move your hand up or down. Scrolls the window under your pointer."
        }
    }

    var shortActionLabel: String {
        switch self {
        case .play: return "Closed hand → Open"
        case .pause: return "Open hand → Closed"
        case .volume: return "Pinch + move up/down"
        case .seek: return "Pinch + move left/right"
        case .trackSkip: return "Point left/right + hold"
        case .scroll: return "Index & middle up + move"
        }
    }
}

/// Looping 3-beat teaching animation (start pose → movement → result) for each gesture lesson (spec §5.2).
/// Respects Reduce Motion and animationIntensity.
struct GestureLessonAnimationView: View {
    let lesson: GestureLesson
    var reducedMotion: Bool = false

    @State private var phase: Double = 0
    private let timer = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                )
            content
                .padding(16)
        }
        .frame(height: 150)
        .onReceive(timer) { _ in
            let step = reducedMotion ? 0.008 : 0.012
            phase = (phase + step).truncatingRemainder(dividingBy: 1.0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(lesson.title) animation: \(lesson.instruction)")
    }

    @ViewBuilder
    private var content: some View {
        switch lesson {
        case .play:
            let opened = phase > 0.38
            let showBadge = phase > 0.45 && phase < 0.90
            HStack(spacing: 24) {
                VectorHandView(pose: opened ? .open : .fist, accent: opened ? .green : .primary, size: 78)
                    .scaleEffect(opened && !reducedMotion ? 1.06 : 1.0)
                    .animation(.easeOut(duration: 0.25), value: opened)
                VStack(spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.green)
                        .scaleEffect(showBadge ? 1.0 : 0.6)
                        .opacity(showBadge ? 1 : 0.2)
                    Text("Play")
                        .font(.headline)
                        .opacity(showBadge ? 1 : 0.35)
                }
                .animation(.easeOut(duration: 0.22), value: showBadge)
            }

        case .pause:
            let closed = phase > 0.38
            let showBadge = phase > 0.45 && phase < 0.90
            HStack(spacing: 24) {
                VectorHandView(pose: closed ? .fist : .open, accent: closed ? .orange : .primary, size: 78)
                    .scaleEffect(closed && !reducedMotion ? 0.95 : 1.0)
                    .animation(.easeOut(duration: 0.25), value: closed)
                VStack(spacing: 6) {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.orange)
                        .scaleEffect(showBadge ? 1.0 : 0.6)
                        .opacity(showBadge ? 1 : 0.2)
                    Text("Pause")
                        .font(.headline)
                        .opacity(showBadge ? 1 : 0.35)
                }
                .animation(.easeOut(duration: 0.22), value: showBadge)
            }

        case .volume:
            // Smooth rise then fall
            let wave = sin(phase * .pi * 2 - .pi / 2) * 0.5 + 0.5   // 0...1...0
            let yOff = reducedMotion ? 0 : (0.5 - wave) * 34
            HStack(spacing: 28) {
                VectorHandView(pose: .pinch, accent: .blue, size: 76)
                    .offset(y: yOff)
                VStack(spacing: 6) {
                    ZStack(alignment: .bottom) {
                        Capsule().fill(Color.primary.opacity(0.14)).frame(width: 14, height: 76)
                        Capsule().fill(Color.blue).frame(width: 14, height: max(12, 76 * wave))
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "speaker.wave.2.fill").font(.caption)
                        Text("\(Int(wave * 100))%").font(.caption.monospacedDigit())
                    }
                }
            }

        case .seek:
            // 3-beat loop: (1) pinch & move right (+10s -> +20s), (2) pinch & move left (-10s),
            // (3) diagonal movement showing axis lock choosing horizontal once horizontal dominates.
            let beat = Int(phase * 3.0) % 3
            let local = (phase * 3.0).truncatingRemainder(dividingBy: 1.0)
            let prog = max(0, min(1, (local - 0.18) / 0.58))
            let xOff: CGFloat = reducedMotion ? 0 : (beat == 0 ? (-24 + 48 * prog) : (beat == 1 ? (24 - 48 * prog) : (-16 + 38 * prog)))
            let yOff: CGFloat = reducedMotion ? 0 : (beat == 2 ? (12 - 12 * prog) : 0)
            let locked = prog > 0.35
            HStack(spacing: 22) {
                VectorHandView(pose: .pinch, accent: .purple, size: 74)
                    .offset(x: xOff, y: yOff)
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.and.down")
                            .font(.caption)
                            .foregroundStyle(.secondary.opacity(locked ? 0.25 : 0.7))
                        Image(systemName: beat == 1 ? "backward.fill" : "forward.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.purple)
                            .opacity(locked ? 1 : 0.45)
                    }
                    Text(beat == 0 ? (prog > 0.72 ? "+20s" : "+10s") : (beat == 1 ? "-10s" : (locked ? "Axis locked: Seek" : "Diagonal → waiting…")))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(locked ? .purple : .secondary)
                }
            }

        case .trackSkip:
            let rightHalf = phase < 0.5
            let local = (phase.truncatingRemainder(dividingBy: 0.5)) / 0.5
            let fill = min(1.0, max(0, (local - 0.15) / 0.55))
            let fired = local > 0.70
            HStack(spacing: 26) {
                VectorHandView(pose: rightHalf ? .pointRight : .pointLeft, accent: .teal, size: 76)
                VStack(spacing: 6) {
                    ZStack {
                        Circle().stroke(Color.primary.opacity(0.15), lineWidth: 4)
                        Circle()
                            .trim(from: 0, to: fill)
                            .stroke(Color.teal, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: rightHalf ? "forward.end.fill" : "backward.end.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(fired ? .teal : .primary)
                    }
                    .frame(width: 48, height: 48)
                    Text(rightHalf ? "Next track" : "Previous track")
                        .font(.caption.weight(.semibold))
                }
            }

        case .scroll:
            let wave = sin(phase * .pi * 2) * 0.5 + 0.5
            let yOff = reducedMotion ? 0 : (0.5 - wave) * 28
            HStack(spacing: 26) {
                VectorHandView(pose: .twoFinger, accent: .indigo, size: 76)
                    .offset(y: yOff)
                // Miniature scrolling page
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 68, height: 84)
                    VStack(spacing: 6) {
                        ForEach(0..<5, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(i == 2 ? Color.indigo.opacity(0.55) : Color.primary.opacity(0.22))
                                .frame(width: i == 4 ? 34 : 48, height: 6)
                        }
                    }
                    .offset(y: reducedMotion ? 0 : (0.5 - wave) * 22)
                }
                .clipped()
            }
        }
    }
}
