import Foundation

/// The product name in one place. Rename the app by changing this (and APP_NAME in scripts/build_app.sh).
enum Brand {
    static let name = "Rocky"
    static let tagline = "Control your media and scroll your Mac without touching it."
    static let finishLine = "Now Go Rock it."
    static let privacyPromise = "Your camera is only on while gesture mode is active. Video is processed on this Mac and never recorded or uploaded."
    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    }
    static var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }
}
