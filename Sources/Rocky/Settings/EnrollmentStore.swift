import Foundation
import Combine
import RockyCore

/// Persists the user's personal gesture enrollment profile locally in Application Support.
/// Landmarks and derived feature vectors ONLY — never camera images or video, never uploaded.
@MainActor
final class EnrollmentStore: ObservableObject {
    static let shared = EnrollmentStore()

    @Published private(set) var profile: EnrollmentProfile?

    nonisolated static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent(Brand.name, isDirectory: true)
            .appendingPathComponent("enrollment.json")
    }

    let fileURL: URL

    init(fileURL: URL = EnrollmentStore.defaultFileURL) {
        self.fileURL = fileURL
        load()
    }

    var isEnrolled: Bool {
        profile?.isUsable == true
    }

    var formattedUpdatedDate: String? {
        guard let iso = profile?.updatedAt,
              let date = ISO8601DateFormatter().date(from: iso) else { return nil }
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df.string(from: date)
    }

    func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(EnrollmentProfile.self, from: data) else {
            profile = nil
            return
        }
        profile = decoded
    }

    func save(_ newProfile: EnrollmentProfile) {
        var updated = newProfile
        updated.updatedAt = ISO8601DateFormatter().string(from: Date())
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(updated)
            try data.write(to: fileURL, options: .atomic)
            profile = updated
            Diagnostics.shared.log("enrollment", "saved personal profile (\(updated.samples.count) samples)")
        } catch {
            Diagnostics.shared.log("enrollment", "failed to save profile: \(error.localizedDescription)")
        }
    }

    func deleteEnrollment() {
        try? FileManager.default.removeItem(at: fileURL)
        profile = nil
        Diagnostics.shared.log("enrollment", "deleted local personal enrollment data")
    }
}
