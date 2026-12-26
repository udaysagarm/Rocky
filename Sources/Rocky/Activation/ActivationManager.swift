import Foundation
import AppKit
import Carbon.HIToolbox
import RockyCore

/// Human-readable labels & conflict warnings for recorded shortcuts (spec §6.2 & §6.3).
enum ShortcutDisplay {
    static func keyName(for keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"; case kVK_ANSI_B: return "B"; case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"; case kVK_ANSI_E: return "E"; case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"; case kVK_ANSI_H: return "H"; case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"; case kVK_ANSI_K: return "K"; case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"; case kVK_ANSI_N: return "N"; case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"; case kVK_ANSI_Q: return "Q"; case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"; case kVK_ANSI_T: return "T"; case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"; case kVK_ANSI_W: return "W"; case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"; case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"; case kVK_ANSI_1: return "1"; case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"; case kVK_ANSI_4: return "4"; case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"; case kVK_ANSI_7: return "7"; case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Escape: return "Esc"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"; case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"; case kVK_DownArrow: return "↓"
        case kVK_F1: return "F1"; case kVK_F2: return "F2"; case kVK_F3: return "F3"; case kVK_F4: return "F4"
        case kVK_F5: return "F5"; case kVK_F6: return "F6"; case kVK_F7: return "F7"; case kVK_F8: return "F8"
        case kVK_F9: return "F9"; case kVK_F10: return "F10"; case kVK_F11: return "F11"; case kVK_F12: return "F12"
        case kVK_ANSI_Minus: return "-"; case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["; case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Semicolon: return ";"; case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","; case kVK_ANSI_Period: return "."; case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"; case kVK_ANSI_Backslash: return "\\"
        default: return "Key \(keyCode)"
        }
    }

    static func keyCaps(for shortcut: RecordedShortcut) -> [String] {
        var caps = shortcut.modifiers.map { m -> String in
            if let side = m.sideLabel {
                return "\(side.capitalized) \(m.symbol)"
            }
            return m.symbol
        }
        if let code = shortcut.keyCode { caps.append(keyName(for: code)) }
        return caps
    }

    static func summary(for shortcut: RecordedShortcut, mode: ActivationMode) -> String {
        let keys = keyCaps(for: shortcut).joined(separator: " + ")
        switch mode {
        case .hold: return "Hold \(keys)"
        case .toggle: return "Press \(keys)"
        case .doublePressToggle: return "Double-press \(keys)"
        }
    }

    /// Plain-language conflict warnings (spec §6.3).
    static func conflictWarning(for shortcut: RecordedShortcut, mode: ActivationMode) -> String? {
        if shortcut.usesFunctionKey {
            return "The fn / Globe key may be set in System Settings to open Emoji, Dictation, or switch input sources. If that gets in the way, pick another key like Right Option."
        }
        let cats = shortcut.modifierCategories
        if let code = shortcut.keyCode {
            if cats == [.command] {
                switch Int(code) {
                case kVK_Space: return "⌘ Space is macOS Spotlight Search. Using it here will conflict with Spotlight."
                case kVK_ANSI_Q: return "⌘ Q quits the frontmost app on macOS. Choose a different shortcut."
                case kVK_ANSI_W: return "⌘ W closes the frontmost window on macOS. Choose a different shortcut."
                case kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_A, kVK_ANSI_S:
                    return "⌘ \(keyName(for: code)) is a standard editing shortcut used by almost every Mac app."
                case kVK_Tab: return "⌘ Tab switches between apps on macOS."
                default: break
                }
            }
            if cats == [.command, .shift] && (Int(code) == kVK_ANSI_3 || Int(code) == kVK_ANSI_4 || Int(code) == kVK_ANSI_5) {
                return "⌘⇧\(keyName(for: code)) is a macOS screenshot shortcut."
            }
            if cats.isEmpty && mode != .doublePressToggle {
                return "A plain letter or key without modifiers will trigger whenever you type. Add a modifier key or pick a modifier like Right Option."
            }
        }
        if shortcut.isCapsLock {
            return "Caps Lock toggles uppercase typing whenever pressed. Right Option is usually less disruptive."
        }
        return nil
    }
}

/// Global key monitoring + shortcut recording (spec §6).
/// Uses NSEvent global + local monitors (needs Accessibility permission to see keys while other apps are focused).
@MainActor
final class ActivationManager: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var monitoringActive = false
    @Published private(set) var registrationError: String?

    var onOutput: ((ActivationOutput) -> Void)?
    private var onRecorded: ((RecordedShortcut) -> Void)?

    private var engine: ActivationEngine
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var recordMonitor: Any?

    // Track currently depressed specific modifier keys so we can emit modifierDown/modifierUp cleanly.
    private var activeModifierCodes: Set<UInt16> = []
    private var recordHeldModifiers: [ModifierKey] = []

    init(shortcut: RecordedShortcut, mode: ActivationMode, doublePressWindowMs: Int) {
        self.engine = ActivationEngine(
            shortcut: shortcut,
            mode: mode,
            doublePressWindow: Double(doublePressWindowMs) / 1000.0
        )
    }

    func configure(shortcut: RecordedShortcut, mode: ActivationMode, doublePressWindowMs: Int) {
        engine.shortcut = shortcut
        engine.mode = mode
        engine.doublePressWindow = Double(doublePressWindowMs) / 1000.0
        engine.reset()
        activeModifierCodes.removeAll()
        Diagnostics.shared.log("activation", "configured \(ShortcutDisplay.summary(for: shortcut, mode: mode)) window=\(doublePressWindowMs)ms")
    }

    func startMonitoring() {
        stopMonitoring()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor in self?.processEvent(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if self?.isRecording == true { return event }
            self?.processEvent(event)
            return event
        }
        monitoringActive = (globalMonitor != nil || localMonitor != nil)
        registrationError = monitoringActive ? nil : "Could not install keyboard monitor. Check Accessibility permission in System Settings."
        Diagnostics.shared.log("activation", "monitoring started active=\(monitoringActive)")
    }

    func stopMonitoring() {
        if let g = globalMonitor { NSEvent.removeMonitor(g); globalMonitor = nil }
        if let l = localMonitor { NSEvent.removeMonitor(l); localMonitor = nil }
        monitoringActive = false
        engine.reset()
        activeModifierCodes.removeAll()
    }

    // MARK: - Shortcut recording

    func beginRecording(completion: @escaping (RecordedShortcut) -> Void) {
        cancelRecording()
        isRecording = true
        onRecorded = completion
        recordHeldModifiers = []
        recordMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self else { return event }
            self.handleRecordEvent(event)
            return nil   // consume while recording
        }
    }

    func cancelRecording() {
        if let m = recordMonitor { NSEvent.removeMonitor(m); recordMonitor = nil }
        isRecording = false
        onRecorded = nil
        recordHeldModifiers = []
    }

    private func handleRecordEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == UInt16(kVK_Escape) {
                cancelRecording()
                return
            }
            let sc = RecordedShortcut(keyCode: event.keyCode, modifiers: recordHeldModifiers)
            finishRecording(sc)
        } else if event.type == .flagsChanged {
            guard let mod = ModifierKey(rawValue: event.keyCode) else { return }
            if mod == .capsLock {
                finishRecording(RecordedShortcut(keyCode: nil, modifiers: [.capsLock]))
                return
            }
            let isDown = isModifierPressed(mod, flags: event.modifierFlags)
            if isDown {
                if !recordHeldModifiers.contains(mod) { recordHeldModifiers.append(mod) }
            } else {
                // Modifier released without pressing a non-modifier key -> record the modifier(s)!
                if !recordHeldModifiers.isEmpty {
                    let sc = RecordedShortcut(keyCode: nil, modifiers: recordHeldModifiers)
                    finishRecording(sc)
                }
            }
        }
    }

    private func finishRecording(_ shortcut: RecordedShortcut) {
        let cb = onRecorded
        cancelRecording()
        cb?(shortcut)
    }

    // MARK: - Event translation

    private func processEvent(_ event: NSEvent) {
        guard !isRecording else { return }
        let t = ProcessInfo.processInfo.systemUptime
        var outputs: [ActivationOutput] = []

        switch event.type {
        case .flagsChanged:
            guard let mod = ModifierKey(rawValue: event.keyCode) else { return }
            if mod == .capsLock {
                outputs = engine.handle(.capsLockPressed, at: t)
            } else {
                let pressed = isModifierPressed(mod, flags: event.modifierFlags)
                if pressed {
                    if !activeModifierCodes.contains(event.keyCode) {
                        activeModifierCodes.insert(event.keyCode)
                        outputs = engine.handle(.modifierDown(mod), at: t)
                    }
                } else {
                    if activeModifierCodes.contains(event.keyCode) {
                        activeModifierCodes.remove(event.keyCode)
                        outputs = engine.handle(.modifierUp(mod), at: t)
                    }
                }
            }
        case .keyDown:
            outputs = engine.handle(.keyDown(event.keyCode, isRepeat: event.isARepeat), at: t)
        case .keyUp:
            outputs = engine.handle(.keyUp(event.keyCode), at: t)
        default:
            return
        }

        for out in outputs {
            onOutput?(out)
        }
    }

    private func isModifierPressed(_ mod: ModifierKey, flags: NSEvent.ModifierFlags) -> Bool {
        switch mod.category {
        case .command: return flags.contains(.command)
        case .shift: return flags.contains(.shift)
        case .option: return flags.contains(.option)
        case .control: return flags.contains(.control)
        case .function: return flags.contains(.function)
        case .capsLock: return flags.contains(.capsLock)
        }
    }
}
