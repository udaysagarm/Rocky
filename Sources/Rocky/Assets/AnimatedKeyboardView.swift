import SwiftUI
import RockyCore

/// Animated Mac keyboard diagram highlighting the user's chosen shortcut and demonstrating
/// hold, press-to-toggle, or double-press-to-toggle with a miniature overlay appearing (spec §5.2, §6.2).
struct AnimatedKeyboardView: View {
    let shortcut: RecordedShortcut
    let mode: ActivationMode
    var reducedMotion: Bool = false

    @State private var tick: Int = 0
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    // 12-tick loop (3.0 seconds)
    private var keyPressed: Bool {
        let t = tick % 12
        switch mode {
        case .hold:
            return t >= 2 && t <= 7
        case .toggle:
            return t == 2 || t == 8
        case .doublePressToggle:
            return t == 2 || t == 4
        }
    }

    private var overlayVisible: Bool {
        let t = tick % 12
        switch mode {
        case .hold:
            return t >= 2 && t <= 7
        case .toggle:
            return t >= 2 && t < 8
        case .doublePressToggle:
            return t >= 4 && t <= 10
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            // Mini overlay demonstration
            HStack(spacing: 8) {
                Image(systemName: overlayVisible ? "hand.raised.fill" : "hand.raised")
                    .foregroundStyle(overlayVisible ? .green : .secondary)
                Text(overlayVisible ? "Gesture mode on" : "Gesture mode off")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(overlayVisible ? .primary : .secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(overlayVisible ? Color.green.opacity(0.16) : Color.primary.opacity(0.06)))
            .scaleEffect(overlayVisible || reducedMotion ? 1.0 : 0.94)
            .animation(.easeOut(duration: 0.2), value: overlayVisible)

            // Key-cap row highlighting chosen shortcut
            HStack(spacing: 8) {
                ForEach(Array(ShortcutDisplay.keyCaps(for: shortcut).enumerated()), id: \.offset) { idx, label in
                    if idx > 0 {
                        Text("+").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    }
                    KeyCapView(label: label, highlighted: true, pressed: keyPressed && !reducedMotion)
                }
            }

            // Bottom modifier row context (simplified MacBook bottom row)
            HStack(spacing: 4) {
                miniKey("fn", match: shortcut.modifiers.contains(.function))
                miniKey("⌃", match: shortcut.modifiers.contains(.leftControl))
                miniKey("⌥", match: shortcut.modifiers.contains(.leftOption))
                miniKey("⌘", width: 34, match: shortcut.modifiers.contains(.leftCommand))
                miniKey("Space", width: 88, match: shortcut.keyCode == 49)
                miniKey("⌘", width: 34, match: shortcut.modifiers.contains(.rightCommand))
                miniKey("⌥", match: shortcut.modifiers.contains(.rightOption))
            }
            .opacity(0.9)

            Text(modeCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
        .onReceive(timer) { _ in tick += 1 }
    }

    private var modeCaption: String {
        let caps = ShortcutDisplay.keyCaps(for: shortcut).joined(separator: " + ")
        switch mode {
        case .hold: return "Hold \(caps) to listen; release to turn off."
        case .toggle: return "Press \(caps) once to turn on, again to turn off."
        case .doublePressToggle: return "Tap \(caps) twice quickly to toggle gesture mode."
        }
    }

    @ViewBuilder
    private func miniKey(_ text: String, width: CGFloat = 26, match: Bool) -> some View {
        Text(text)
            .font(.system(size: 9, weight: match ? .bold : .regular))
            .frame(width: width, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(match ? (keyPressed ? Color.accentColor : Color.accentColor.opacity(0.28)) : Color.primary.opacity(0.08))
            )
            .foregroundStyle(match && keyPressed ? .white : .primary)
            .offset(y: match && keyPressed && !reducedMotion ? 1.5 : 0)
            .animation(.easeOut(duration: 0.12), value: keyPressed)
    }
}

struct KeyCapView: View {
    let label: String
    var highlighted: Bool = false
    var pressed: Bool = false

    var body: some View {
        Text(label)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(pressed ? Color.accentColor : (highlighted ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.08)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(highlighted ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.2), lineWidth: 1)
            )
            .foregroundStyle(pressed ? .white : .primary)
            .offset(y: pressed ? 2 : 0)
            .animation(.easeOut(duration: 0.12), value: pressed)
    }
}
