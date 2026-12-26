import Foundation
import AppKit
import UniformTypeIdentifiers

/// Local, privacy-safe diagnostics: state transitions, classification decisions and numbers only.
/// Never frames, images or video. Kept in memory (ring buffer) and appended to
/// ~/Library/Logs/<App>/diagnostics.log. No network.
final class Diagnostics {
    static let shared = Diagnostics()
    private let queue = DispatchQueue(label: "rocky.diagnostics")
    private var lines: [String] = []
    private let maxLines = 4000
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private lazy var fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/\(Brand.name)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("diagnostics.log")
    }()
    private var handle: FileHandle?

    func log(_ category: String, _ message: String) {
        let ts = Date()
        queue.async {
            let line = "\(self.formatter.string(from: ts)) [\(category)] \(message)"
            self.lines.append(line)
            if self.lines.count > self.maxLines { self.lines.removeFirst(self.lines.count - self.maxLines) }
            self.appendToFile(line + "\n")
        }
    }

    private func appendToFile(_ s: String) {
        if handle == nil {
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            }
            // Keep the file bounded (~2 MB): rotate by truncation.
            if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let size = attrs[.size] as? NSNumber, size.intValue > 2_000_000 {
                try? Data().write(to: fileURL)
            }
            handle = try? FileHandle(forWritingTo: fileURL)
            handle?.seekToEndOfFile()
        }
        if let d = s.data(using: .utf8) { handle?.write(d) }
    }

    func snapshot() -> String { queue.sync { lines.joined(separator: "\n") } }

    @MainActor
    func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(Brand.name)-diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            let header = """
            \(Brand.name) \(Brand.version) (\(Brand.build)) diagnostics
            macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
            Contains state transitions and numbers only — no images or video.

            """
            try? (header + snapshot()).write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
