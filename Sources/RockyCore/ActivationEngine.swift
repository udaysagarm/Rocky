import Foundation

public enum ActivationMode: String, Codable, CaseIterable, Identifiable {
    case hold, toggle, doublePressToggle
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .hold: return "Hold"
        case .toggle: return "Press to toggle"
        case .doublePressToggle: return "Double-press to toggle"
        }
    }
    public var explanation: String {
        switch self {
        case .hold: return "Gesture mode is on only while you hold the shortcut. Release to turn the camera off."
        case .toggle: return "Press once to turn gesture mode on, press again to turn it off."
        case .doublePressToggle: return "Tap the key twice quickly to turn gesture mode on or off. Leaves both hands free."
        }
    }
}

/// Virtual key codes for modifier keys (left/right are distinct where macOS reports them distinctly).
public enum ModifierKey: UInt16, CaseIterable, Codable {
    case leftCommand = 55, rightCommand = 54
    case leftShift = 56, rightShift = 60
    case leftOption = 58, rightOption = 61
    case leftControl = 59, rightControl = 62
    case function = 63
    case capsLock = 57

    public enum Category: String, Codable { case command, shift, option, control, function, capsLock }
    public var category: Category {
        switch self {
        case .leftCommand, .rightCommand: return .command
        case .leftShift, .rightShift: return .shift
        case .leftOption, .rightOption: return .option
        case .leftControl, .rightControl: return .control
        case .function: return .function
        case .capsLock: return .capsLock
        }
    }
    public var displayName: String {
        switch self {
        case .leftCommand: return "Left ⌘ Command"
        case .rightCommand: return "Right ⌘ Command"
        case .leftShift: return "Left ⇧ Shift"
        case .rightShift: return "Right ⇧ Shift"
        case .leftOption: return "Left ⌥ Option"
        case .rightOption: return "Right ⌥ Option"
        case .leftControl: return "Left ⌃ Control"
        case .rightControl: return "Right ⌃ Control"
        case .function: return "fn / Globe"
        case .capsLock: return "⇪ Caps Lock"
        }
    }
    public var symbol: String {
        switch category {
        case .command: return "⌘"
        case .shift: return "⇧"
        case .option: return "⌥"
        case .control: return "⌃"
        case .function: return "fn"
        case .capsLock: return "⇪"
        }
    }
    public var sideLabel: String? {
        switch self {
        case .leftCommand, .leftShift, .leftOption, .leftControl: return "left"
        case .rightCommand, .rightShift, .rightOption, .rightControl: return "right"
        default: return nil
        }
    }
}

/// A user-recorded shortcut: either modifier key(s) alone, or a key plus modifiers.
public struct RecordedShortcut: Codable, Equatable {
    /// Non-modifier key code, or nil for a modifier-only shortcut.
    public var keyCode: UInt16?
    /// Specific modifier keys (left/right distinct).
    public var modifiers: [ModifierKey]

    public init(keyCode: UInt16?, modifiers: [ModifierKey]) {
        self.keyCode = keyCode
        self.modifiers = modifiers.sorted { $0.rawValue < $1.rawValue }
    }

    public static let rightOption = RecordedShortcut(keyCode: nil, modifiers: [.rightOption])

    public var isModifierOnly: Bool { keyCode == nil }
    public var keyCount: Int { modifiers.count + (keyCode == nil ? 0 : 1) }
    public var isSingleKey: Bool { keyCount == 1 }
    public var isCapsLock: Bool { keyCode == nil && modifiers == [.capsLock] }
    public var usesFunctionKey: Bool { modifiers.contains(.function) }
    public var modifierCategories: Set<ModifierKey.Category> { Set(modifiers.map(\.category)) }

    /// Modes that make sense for this input, with the reason others are disabled.
    public func availability(of mode: ActivationMode) -> (allowed: Bool, reason: String?) {
        switch mode {
        case .doublePressToggle:
            return isSingleKey ? (true, nil) : (false, "Double-press needs a single key, not a combination.")
        case .hold:
            return isCapsLock ? (false, "Caps Lock can't be held — macOS only reports when it toggles.") : (true, nil)
        case .toggle:
            return (true, nil)
        }
    }
}

/// Key input fed to the activation engine (converted from NSEvents by the app).
public enum KeyInput: Equatable {
    case modifierDown(ModifierKey)
    case modifierUp(ModifierKey)
    case capsLockPressed
    case keyDown(UInt16, isRepeat: Bool)
    case keyUp(UInt16)
}

public enum ActivationOutput: Equatable { case toggle, holdBegan, holdEnded }

/// Pure hold / press-to-toggle / double-press logic (spec §6). Time in seconds.
public final class ActivationEngine {
    public var shortcut: RecordedShortcut
    public var mode: ActivationMode
    public var doublePressWindow: Double
    /// A modifier tap held longer than this is not a "tap".
    public var maxTapDuration: Double = 0.45

    private var heldModifiers: Set<ModifierKey> = []
    private var heldKeys: Set<UInt16> = []
    private var shortcutDown = false
    private var shortcutDownAt: Double = 0
    private var interfered = false
    private var lastTapAt: Double?
    private var holding = false

    public init(shortcut: RecordedShortcut, mode: ActivationMode, doublePressWindow: Double) {
        self.shortcut = shortcut
        self.mode = mode
        self.doublePressWindow = doublePressWindow
    }

    public func reset() {
        heldModifiers = []; heldKeys = []; shortcutDown = false; interfered = false; lastTapAt = nil
        holding = false
    }

    public func handle(_ input: KeyInput, at t: Double) -> [ActivationOutput] {
        var out: [ActivationOutput] = []
        let sc = shortcut

        switch input {
        case .capsLockPressed:
            if sc.isCapsLock {
                if mode == .doublePressToggle { registerTap(at: t, &out) } else { out.append(.toggle) }
            } else if shortcutDown { interfered = true }

        case .modifierDown(let m):
            heldModifiers.insert(m)
            if sc.isModifierOnly {
                if Set(sc.modifiers) == heldModifiers && heldKeys.isEmpty {
                    if !shortcutDown {
                        shortcutDown = true; shortcutDownAt = t; interfered = false
                        if mode == .hold { holding = true; out.append(.holdBegan) }
                    }
                } else if shortcutDown {
                    interfered = true   // another modifier joined → used as modifier, not a tap
                    if mode == .hold && holding && !Set(sc.modifiers).contains(m) { holding = false; out.append(.holdEnded) }
                }
            } else if shortcutDown {
                interfered = true
            }

        case .modifierUp(let m):
            heldModifiers.remove(m)
            if shortcutDown && sc.modifiers.contains(m) {
                shortcutDown = false
                if sc.isModifierOnly {
                    let clean = !interfered && (t - shortcutDownAt) <= maxTapDuration
                    switch mode {
                    case .hold: if holding { holding = false; out.append(.holdEnded) }
                    case .toggle: if clean { out.append(.toggle) }
                    case .doublePressToggle: if clean { registerTap(at: t, &out) } else { lastTapAt = nil }
                    }
                } else if mode == .hold && holding {
                    holding = false; out.append(.holdEnded)
                }
            }

        case .keyDown(let k, let isRepeat):
            if isRepeat { break }
            heldKeys.insert(k)
            if let key = sc.keyCode, key == k,
               Set(heldModifiers.map(\.category)).subtracting([.capsLock]) == sc.modifierCategories {
                shortcutDown = true; shortcutDownAt = t; interfered = false
                switch mode {
                case .hold: holding = true; out.append(.holdBegan)
                case .toggle: out.append(.toggle)
                case .doublePressToggle: break   // decided on key up
                }
            } else if shortcutDown {
                interfered = true
                if sc.isModifierOnly && mode == .hold && holding { holding = false; out.append(.holdEnded) }
            } else if !sc.isModifierOnly && sc.keyCode != k {
                lastTapAt = nil
            } else if sc.isModifierOnly {
                lastTapAt = nil   // typing between taps breaks a double-press
            }

        case .keyUp(let k):
            heldKeys.remove(k)
            if let key = sc.keyCode, key == k, shortcutDown {
                shortcutDown = false
                if mode == .hold && holding { holding = false; out.append(.holdEnded) }
                if mode == .doublePressToggle {
                    if !interfered && (t - shortcutDownAt) <= maxTapDuration { registerTap(at: t, &out) } else { lastTapAt = nil }
                }
            }
        }
        return out
    }

    private func registerTap(at t: Double, _ out: inout [ActivationOutput]) {
        if let last = lastTapAt, t - last <= doublePressWindow + maxTapDuration * 0.5 {
            lastTapAt = nil
            out.append(.toggle)
        } else {
            lastTapAt = t
        }
    }
}
