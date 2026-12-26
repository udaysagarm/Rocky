import Foundation
import Combine
import RockyCore

enum HandPreference: String, Codable, CaseIterable, Identifiable {
    case either, left, right
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum OverlayPosition: String, Codable, CaseIterable, Identifiable {
    case bottomCenter, bottomLeft, bottomRight, topCenter, topLeft, topRight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bottomCenter: return "Bottom centre"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        case .topCenter: return "Top centre"
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        }
    }
}

enum OverlaySize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var scale: Double { switch self { case .small: return 0.85; case .medium: return 1.0; case .large: return 1.3 } }
}

enum AnimationIntensity: String, Codable, CaseIterable, Identifiable, Comparable {
    case minimal, reduced, full
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    private var rank: Int { switch self { case .minimal: return 0; case .reduced: return 1; case .full: return 2 } }
    static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
}

enum MenuBarIconStyle: String, Codable, CaseIterable, Identifiable {
    case hand, handWave
    var id: String { rawValue }
    var title: String { self == .hand ? "Raised hand" : "Waving hand" }
}

enum RecognitionMode: String, Codable, CaseIterable, Identifiable {
    case standard, personal
    var id: String { rawValue }
    var title: String { self == .personal ? "Personal (Enrolled)" : "Standard (Rule-Based)" }
}

/// Setup progress, persisted so setup is resumable.
enum SetupStep: Int, Codable, CaseIterable {
    case welcome, camera, accessibility, activation, handPosition
    case lessonPlay, lessonPause, lessonVolume, lessonSeek, lessonTrack, lessonScroll
    case tryIt, done
}

/// Persisted user settings (spec appendix). Stored as one JSON blob in UserDefaults.
struct AppSettings: Codable, Equatable {
    var activationShortcut: RecordedShortcut = .rightOption
    var activationMode: ActivationMode = .doublePressToggle
    var doublePressWindowMs: Int = 350
    var autoOffSeconds: Int? = 10               // nil = never
    var sensitivity: Double = 0.5               // 0 = deliberate, 1 = sensitive
    var holdDurationMs: Int = 400               // point-and-hold time
    var seekSeconds: Int = 10
    var scrollSpeed: Double = 1.0
    var invertScroll: Bool = false
    var preferredHand: HandPreference = .either
    var overlayPosition: OverlayPosition = .bottomCenter
    var overlaySize: OverlaySize = .medium
    var animationIntensity: AnimationIntensity = .full
    var showOverlayLabels: Bool = true
    var launchAtLogin: Bool = false
    var menuBarIconStyle: MenuBarIconStyle = .hand
    var setupCompleted: Bool = false
    var setupStep: SetupStep = .welcome
    var developerDebug: Bool = false
    var cameraUniqueID: String? = nil
    var recognitionMode: RecognitionMode = .standard

    init() {}

    // Tolerant decoding so adding settings never wipes existing ones.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.defaultValue
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        activationShortcut = v(.activationShortcut, d.activationShortcut)
        activationMode = v(.activationMode, d.activationMode)
        doublePressWindowMs = v(.doublePressWindowMs, d.doublePressWindowMs)
        autoOffSeconds = c.contains(.autoOffSeconds) ? (try? c.decodeIfPresent(Int.self, forKey: .autoOffSeconds)) ?? nil : d.autoOffSeconds
        sensitivity = v(.sensitivity, d.sensitivity)
        holdDurationMs = v(.holdDurationMs, d.holdDurationMs)
        seekSeconds = v(.seekSeconds, d.seekSeconds)
        scrollSpeed = v(.scrollSpeed, d.scrollSpeed)
        invertScroll = v(.invertScroll, d.invertScroll)
        preferredHand = v(.preferredHand, d.preferredHand)
        overlayPosition = v(.overlayPosition, d.overlayPosition)
        overlaySize = v(.overlaySize, d.overlaySize)
        animationIntensity = v(.animationIntensity, d.animationIntensity)
        showOverlayLabels = v(.showOverlayLabels, d.showOverlayLabels)
        launchAtLogin = v(.launchAtLogin, d.launchAtLogin)
        menuBarIconStyle = v(.menuBarIconStyle, d.menuBarIconStyle)
        setupCompleted = v(.setupCompleted, d.setupCompleted)
        setupStep = v(.setupStep, d.setupStep)
        developerDebug = v(.developerDebug, d.developerDebug)
        cameraUniqueID = v(.cameraUniqueID, d.cameraUniqueID)
        recognitionMode = v(.recognitionMode, d.recognitionMode)
    }

    static let defaultValue = AppSettings()

    var thresholds: GestureThresholds {
        GestureThresholds.default.adjusted(sensitivity: sensitivity, holdDuration: Double(holdDurationMs) / 1000)
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()
    private let key = "RockySettings.v1"

    @Published var settings: AppSettings {
        didSet { if settings != oldValue { save() } }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let s = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = s
        } else {
            settings = AppSettings()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func resetToDefaults() {
        var s = AppSettings()
        s.setupCompleted = settings.setupCompleted
        s.setupStep = settings.setupStep
        settings = s
    }
}
