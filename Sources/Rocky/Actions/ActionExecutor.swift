import Foundation
import AppKit
import CoreGraphics
import CoreAudio
import AudioToolbox
import RockyCore

enum PlaybackState {
    case playing
    case paused
    case nothingPlaying
    case unknown
}

enum PlaybackOutcome: Equatable {
    case played
    case paused
    case alreadyPlaying
    case alreadyPaused
    case nothingPlaying
    case toggled
    case permissionDenied
}

/// Performs system actions for recognized gestures (spec §10):
/// media keys, per-app seek strategies, playback-state-aware play/pause, volume, and scroll.
@MainActor
final class ActionExecutor {

    // MARK: - Accessibility permission

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func promptAccessibilityIfNeeded() -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    // MARK: - Rate-limiting state for continuous volume

    private var volumeAccumulator: Double = 0
    private var lastVolumePostTime: CFTimeInterval = 0
    private let volumeStepThreshold: Double = 0.035   // image-height travel per 1 volume tick
    private let volumeMinInterval: CFTimeInterval = 0.06

    // MARK: - Play / Pause

    func performPlay() -> PlaybackOutcome {
        guard Self.isAccessibilityTrusted else { return .permissionDenied }
        let state = queryPlaybackState()
        Diagnostics.shared.log("action", "play requested; detected playbackState=\(state)")
        switch state {
        case .playing:
            return .alreadyPlaying
        case .paused:
            postMediaKey(NX_KEYTYPE_PLAY)
            return .played
        case .nothingPlaying:
            return .nothingPlaying
        case .unknown:
            postMediaKey(NX_KEYTYPE_PLAY)
            return .toggled
        }
    }

    func performPause() -> PlaybackOutcome {
        guard Self.isAccessibilityTrusted else { return .permissionDenied }
        let state = queryPlaybackState()
        Diagnostics.shared.log("action", "pause requested; detected playbackState=\(state)")
        switch state {
        case .paused:
            return .alreadyPaused
        case .playing:
            postMediaKey(NX_KEYTYPE_PLAY)
            return .paused
        case .nothingPlaying:
            return .nothingPlaying
        case .unknown:
            postMediaKey(NX_KEYTYPE_PLAY)
            return .toggled
        }
    }

    // MARK: - Track Skip

    @discardableResult
    func performTrackSkip(_ direction: HorizontalDirection) -> Bool {
        guard Self.isAccessibilityTrusted else { return false }
        let key = direction == .right ? NX_KEYTYPE_NEXT : NX_KEYTYPE_PREVIOUS
        Diagnostics.shared.log("action", "trackSkip \(direction.rawValue)")
        postMediaKey(key)
        return true
    }

    // MARK: - Seek (per-app strategy table in one place — spec §10)

    private enum SeekStrategy {
        case appleMusicScript
        case spotifyScript
        case arrowKeys(stepSeconds: Int)
        case mediaSeekKey
    }

    /// Central per-app seek strategy mapping.
    private static func seekStrategy(for bundleID: String?) -> SeekStrategy {
        switch bundleID {
        case "com.apple.Music":
            return .appleMusicScript
        case "com.spotify.client":
            return .spotifyScript
        case "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox",
             "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac",
             "com.kagi.kagimacOS", "com.operasoftware.Opera",
             "com.apple.QuickTimePlayerX", "org.videolan.vlc", "com.colliderli.iina":
            // Browsers (YouTube, etc.) and local video players respond to Left/Right arrows (~5s per tap).
            return .arrowKeys(stepSeconds: 5)
        default:
            // Default: if Apple Music or Spotify is running in the background and actively playing,
            // seek that app; otherwise fall back to arrow keys.
            if isAppRunning("com.apple.Music") { return .appleMusicScript }
            if isAppRunning("com.spotify.client") { return .spotifyScript }
            return .arrowKeys(stepSeconds: 5)
        }
    }

    @discardableResult
    func performSeek(_ direction: HorizontalDirection, seconds: Int) -> Bool {
        guard Self.isAccessibilityTrusted else { return false }
        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let strategy = Self.seekStrategy(for: frontBundle)
        let delta = direction == .right ? seconds : -seconds
        Diagnostics.shared.log("action", "seek \(delta)s front=\(frontBundle ?? "none") strategy=\(strategy)")

        switch strategy {
        case .appleMusicScript:
            let ok = runAppleScript("""
                tell application "Music"
                    if player state is not stopped then
                        set newPos to (player position) + (\(delta))
                        if newPos < 0 then set newPos to 0
                        set player position to newPos
                        return "ok"
                    end if
                end tell
                """)
            if !ok { postMediaKey(direction == .right ? NX_KEYTYPE_FAST : NX_KEYTYPE_REWIND) }
        case .spotifyScript:
            let ok = runAppleScript("""
                tell application "Spotify"
                    if player state is not stopped then
                        set newPos to (player position) + (\(delta))
                        if newPos < 0 then set newPos to 0
                        set player position to newPos
                        return "ok"
                    end if
                end tell
                """)
            if !ok { postMediaKey(direction == .right ? NX_KEYTYPE_FAST : NX_KEYTYPE_REWIND) }
        case .arrowKeys(let step):
            let presses = max(1, min(6, Int(round(Double(seconds) / Double(max(1, step))))))
            let keyCode: CGKeyCode = direction == .right ? 124 : 123   // Right / Left arrow
            for _ in 0..<presses {
                postVirtualKey(keyCode)
            }
        case .mediaSeekKey:
            postMediaKey(direction == .right ? NX_KEYTYPE_FAST : NX_KEYTYPE_REWIND)
        }
        return true
    }

    // MARK: - Volume (continuous, rate-limited media keys + real system volume readout)

    func beginVolume() {
        volumeAccumulator = 0
        lastVolumePostTime = 0
    }

    /// Processes vertical pinch delta (+ = up). Returns the current system volume (0...1).
    func applyVolumeDelta(_ dy: Double) -> Double {
        guard Self.isAccessibilityTrusted else { return currentSystemVolume() }
        volumeAccumulator += dy
        let now = CACurrentMediaTime()
        if abs(volumeAccumulator) >= volumeStepThreshold && (now - lastVolumePostTime) >= volumeMinInterval {
            let steps = min(2, Int(abs(volumeAccumulator) / volumeStepThreshold))
            let up = volumeAccumulator > 0
            volumeAccumulator -= (up ? 1 : -1) * Double(steps) * volumeStepThreshold
            lastVolumePostTime = now
            for _ in 0..<steps {
                postMediaKey(up ? NX_KEYTYPE_SOUND_UP : NX_KEYTYPE_SOUND_DOWN)
            }
        }
        return currentSystemVolume()
    }

    func currentSystemVolume() -> Double {
        var deviceID = AudioObjectID(kAudioObjectSystemObject)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr else {
            return 0.5
        }
        var vol: Float32 = 0.5
        var volSize = UInt32(MemoryLayout<Float32>.size)
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &volAddr),
           AudioObjectGetPropertyData(deviceID, &volAddr, 0, nil, &volSize, &vol) == noErr {
            return max(0, min(1, Double(vol)))
        }
        return 0.5
    }

    // MARK: - Scroll (continuous, goes to window under pointer)

    @discardableResult
    func performScroll(dy: Double, speed: Double, invert: Bool) -> Bool {
        guard Self.isAccessibilityTrusted else { return false }
        // Default: content follows the hand (hand moves up -> content moves up -> negative scroll wheel delta on macOS
        // when CGEvent scrollWheel uses pixel units: positive wheel1 scrolls UP / moves content DOWN).
        let sign = invert ? 1.0 : -1.0
        let pixels = Int32(max(-120, min(120, round(dy * 900.0 * speed * sign))))
        guard pixels != 0 else { return true }
        guard let ev = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: pixels,
            wheel2: 0,
            wheel3: 0
        ) else { return false }
        ev.post(tap: .cghidEventTap)
        return true
    }

    // MARK: - Playback state inspection

    /// Checks playback state using public macOS APIs:
    /// 1. If Apple Music or Spotify is running, query its player state when possible.
    /// 2. Otherwise check CoreAudio's `kAudioDevicePropertyDeviceIsRunningSomewhere` on the default output device.
    /// This avoids private frameworks that fail on modern macOS and works cleanly for direct distribution.
    func queryPlaybackState() -> PlaybackState {
        // Check CoreAudio output active state first (instant, zero IPC overhead, works for browsers/YouTube/VLC/Music/Spotify).
        if let audioActive = isDefaultOutputAudioRunning() {
            if audioActive { return .playing }
            // Output is silent: check if any known media app is running; if not, report nothingPlaying or paused.
            if Self.isAppRunning("com.apple.Music") || Self.isAppRunning("com.spotify.client") {
                return .paused
            }
            // A browser or video player may be paused in the foreground.
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
            let mediaBrowsers: Set<String> = [
                "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox",
                "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac",
                "com.apple.QuickTimePlayerX", "org.videolan.vlc", "com.colliderli.iina", "com.apple.TV"
            ]
            if mediaBrowsers.contains(front) { return .paused }
            return .nothingPlaying
        }
        return .unknown
    }

    private func isDefaultOutputAudioRunning() -> Bool? {
        var deviceID = AudioObjectID(kAudioObjectSystemObject)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr else {
            return nil
        }
        var running: UInt32 = 0
        var runSize = UInt32(MemoryLayout<UInt32>.size)
        var runAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &runAddr),
              AudioObjectGetPropertyData(deviceID, &runAddr, 0, nil, &runSize, &running) == noErr else {
            return nil
        }
        return running != 0
    }

    // MARK: - Low-level event posting

    private func postMediaKey(_ key: Int32) {
        func send(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((key << 16) | ((down ? 0xa : 0xb) << 8))
            guard let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ) else { return }
            ev.cgEvent?.post(tap: .cghidEventTap)
        }
        send(down: true)
        send(down: false)
    }

    private func postVirtualKey(_ keyCode: CGKeyCode) {
        let src = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false)
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private static func isAppRunning(_ bundleID: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
    }

    @discardableResult
    private func runAppleScript(_ source: String) -> Bool {
        var err: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return false }
        let res = script.executeAndReturnError(&err)
        return err == nil && res.stringValue == "ok"
    }
}
