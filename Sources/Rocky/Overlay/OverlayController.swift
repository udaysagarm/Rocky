import Foundation
import SwiftUI
import AppKit
import RockyCore

enum OverlayMode: Equatable {
    case hidden
    case activating
    case searching(showHint: Bool)
    case handTracked(pose: HandPose)
    case holdProgress(direction: RockyCore.HorizontalDirection, progress: Double)
    case feedback(icon: String, label: String, accent: FeedbackAccent, pose: HandPose?)
    case pinchGrab
    case pinchSeek(totalSeconds: Int, direction: RockyCore.HorizontalDirection?)
    case volume(level: Double)
    case scroll(direction: Int)   // -1 down, 0 neutral, +1 up
    case notSure(message: String)
    case tooDark
    case handLost
    case permissionProblem(String)
    case deactivating
}

enum FeedbackAccent: Equatable {
    case green, orange, blue, purple, teal, indigo, yellow, red, neutral
    var color: Color {
        switch self {
        case .green: return .green
        case .orange: return .orange
        case .blue: return .blue
        case .purple: return .purple
        case .teal: return .teal
        case .indigo: return .indigo
        case .yellow: return .yellow
        case .red: return .red
        case .neutral: return .primary
        }
    }
}

@MainActor
final class OverlayModel: ObservableObject {
    @Published var mode: OverlayMode = .hidden
    @Published var autoOffRemaining: Double? = nil   // non-nil during final seconds of auto-off
    @Published var autoOffTotal: Double = 3.0
    @Published var showLabels: Bool = true
    @Published var intensity: AnimationIntensity = .full
    @Published var size: OverlaySize = .medium
    @Published var systemReduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    var effectiveIntensity: AnimationIntensity {
        systemReduceMotion ? min(intensity, .reduced) : intensity
    }
}

/// Manages the non-activating, click-through floating HUD NSPanel (spec §5.3 & §8).
@MainActor
final class OverlayController {
    let model = OverlayModel()
    private var panel: NSPanel?
    private var hosting: NSHostingView<OverlayView>?
    private var hideWork: DispatchWorkItem?
    private var returnToListeningWork: DispatchWorkItem?
    private var position: OverlayPosition = .bottomCenter

    init() {
        NotificationCenter.default.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.model.systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
        }
    }

    func applySettings(_ s: AppSettings) {
        position = s.overlayPosition
        model.showLabels = s.showOverlayLabels
        model.intensity = s.animationIntensity
        model.size = s.overlaySize
        if panel?.isVisible == true {
            reposition()
        }
    }

    func showActivating() {
        cancelTimers()
        ensurePanel()
        model.autoOffRemaining = nil
        model.mode = .activating
        presentPanel()
        scheduleReturn(after: 0.55) { [weak self] in
            if case .activating = self?.model.mode {
                self?.model.mode = .searching(showHint: false)
            }
        }
    }

    func showSearching(showHint: Bool) {
        guard panel?.isVisible == true else { return }
        if case .feedback = model.mode { return }
        if case .pinchGrab = model.mode { return }
        if case .pinchSeek = model.mode { return }
        if case .volume = model.mode { return }
        if case .scroll = model.mode { return }
        model.mode = .searching(showHint: showHint)
    }

    func showHandTracked(pose: HandPose) {
        guard panel?.isVisible == true else { return }
        model.autoOffRemaining = nil
        if case .feedback = model.mode { return }
        if case .pinchGrab = model.mode { return }
        if case .pinchSeek = model.mode { return }
        if case .volume = model.mode { return }
        if case .scroll = model.mode { return }
        model.mode = .handTracked(pose: pose)
    }

    func showHoldProgress(_ dir: RockyCore.HorizontalDirection, progress: Double) {
        guard panel?.isVisible == true else { return }
        model.autoOffRemaining = nil
        model.mode = .holdProgress(direction: dir, progress: progress)
    }

    func showFeedback(icon: String, label: String, accent: FeedbackAccent, pose: HandPose? = nil, holdDuration: Double = 0.75) {
        ensurePanel()
        presentPanel()
        model.autoOffRemaining = nil
        model.mode = .feedback(icon: icon, label: label, accent: accent, pose: pose)
        scheduleReturn(after: holdDuration) { [weak self] in
            guard let self else { return }
            if case .feedback = self.model.mode {
                self.model.mode = .handTracked(pose: .unknown)
            }
        }
    }

    func showPinchGrab() {
        ensurePanel()
        presentPanel()
        returnToListeningWork?.cancel()
        model.autoOffRemaining = nil
        model.mode = .pinchGrab
    }

    func showPinchSeek(totalSeconds: Int, direction: RockyCore.HorizontalDirection?) {
        ensurePanel()
        presentPanel()
        returnToListeningWork?.cancel()
        model.autoOffRemaining = nil
        model.mode = .pinchSeek(totalSeconds: totalSeconds, direction: direction)
    }

    func endPinch() {
        scheduleReturn(after: 0.65) { [weak self] in
            guard let self else { return }
            switch self.model.mode {
            case .pinchGrab, .pinchSeek, .volume:
                self.model.mode = .handTracked(pose: .unknown)
            default:
                break
            }
        }
    }

    func showVolume(_ level: Double) {
        ensurePanel()
        presentPanel()
        returnToListeningWork?.cancel()
        model.autoOffRemaining = nil
        model.mode = .volume(level: level)
    }

    func endVolume() {
        scheduleReturn(after: 0.65) { [weak self] in
            if case .volume = self?.model.mode {
                self?.model.mode = .handTracked(pose: .unknown)
            }
        }
    }

    func showScroll(direction: Int) {
        ensurePanel()
        presentPanel()
        returnToListeningWork?.cancel()
        model.autoOffRemaining = nil
        model.mode = .scroll(direction: direction)
    }

    func endScroll() {
        scheduleReturn(after: 0.35) { [weak self] in
            if case .scroll = self?.model.mode {
                self?.model.mode = .handTracked(pose: .unknown)
            }
        }
    }

    func showNotSure(_ message: String) {
        guard panel?.isVisible == true else { return }
        model.mode = .notSure(message: message)
        scheduleReturn(after: 0.9) { [weak self] in
            if case .notSure = self?.model.mode {
                self?.model.mode = .handTracked(pose: .unknown)
            }
        }
    }

    func showTooDark() {
        guard panel?.isVisible == true else { return }
        model.mode = .tooDark
    }

    func showHandLost() {
        guard panel?.isVisible == true else { return }
        model.mode = .handLost
        scheduleReturn(after: 0.8) { [weak self] in
            if case .handLost = self?.model.mode {
                self?.model.mode = .searching(showHint: false)
            }
        }
    }

    func showPermissionProblem(_ message: String) {
        ensurePanel()
        presentPanel()
        model.autoOffRemaining = nil
        model.mode = .permissionProblem(message)
        scheduleHide(after: 3.0)
    }

    func updateAutoOffCountdown(remaining: Double?, total: Double = 3.0) {
        model.autoOffTotal = total
        model.autoOffRemaining = remaining
    }

    func showDeactivating() {
        cancelTimers()
        model.autoOffRemaining = nil
        guard panel?.isVisible == true else {
            model.mode = .hidden
            return
        }
        model.mode = .deactivating
        scheduleHide(after: 0.35)
    }

    func hideImmediately() {
        cancelTimers()
        model.autoOffRemaining = nil
        model.mode = .hidden
        panel?.orderOut(nil)
    }

    // MARK: - Panel lifecycle & positioning

    private func ensurePanel() {
        if panel != nil { return }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 110),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.isMovable = false
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]

        let host = NSHostingView(rootView: OverlayView(model: model))
        host.frame = p.contentView?.bounds ?? .zero
        host.autoresizingMask = [.width, .height]
        p.contentView = host

        self.panel = p
        self.hosting = host
    }

    private func presentPanel() {
        guard let panel else { return }
        reposition()
        panel.orderFrontRegardless()
    }

    /// Positions on the active display (containing the pointer/active window) or built-in display; never duplicates.
    private func reposition() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }

        let scale = model.size.scale
        let w: CGFloat = CGFloat(310 * scale)
        let h: CGFloat = CGFloat(126 * scale)
        let vf = screen.visibleFrame
        let margin: CGFloat = 28

        let x: CGFloat
        let y: CGFloat
        switch position {
        case .bottomCenter:
            x = vf.midX - w / 2; y = vf.minY + margin
        case .bottomLeft:
            x = vf.minX + margin; y = vf.minY + margin
        case .bottomRight:
            x = vf.maxX - w - margin; y = vf.minY + margin
        case .topCenter:
            x = vf.midX - w / 2; y = vf.maxY - h - margin
        case .topLeft:
            x = vf.minX + margin; y = vf.maxY - h - margin
        case .topRight:
            x = vf.maxX - w - margin; y = vf.maxY - h - margin
        }
        panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
    }

    private func scheduleReturn(after delay: Double, _ block: @escaping () -> Void) {
        returnToListeningWork?.cancel()
        let item = DispatchWorkItem(block: block)
        returnToListeningWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func scheduleHide(after delay: Double) {
        hideWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.model.mode = .hidden
            self?.panel?.orderOut(nil)
        }
        hideWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func cancelTimers() {
        hideWork?.cancel(); hideWork = nil
        returnToListeningWork?.cancel(); returnToListeningWork = nil
    }
}
