import Foundation
import RockyCore

/// Command-line offline replay evaluator (Phase 0 + Phase 1 Standard vs Personal comparison).
/// Usage:
///   RockyEvaluator [recordings_dir] [--session <id>] [--enrollment <path>] [--compare] [--json]
func appSupportDir() -> URL {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
    return appSupport.appendingPathComponent("Rocky", isDirectory: true)
}

var args = Array(CommandLine.arguments.dropFirst())
var dirURL = appSupportDir().appendingPathComponent("Recordings", isDirectory: true)
var enrollmentURL: URL? = nil
var compareModes = false
var sessionFilter: String? = nil
var emitJSON = false

var i = 0
while i < args.count {
    let a = args[i]
    if a == "--json" {
        emitJSON = true
    } else if a == "--compare" {
        compareModes = true
    } else if a == "--session", i + 1 < args.count {
        sessionFilter = args[i + 1]
        i += 1
    } else if a == "--enrollment", i + 1 < args.count {
        enrollmentURL = URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath)
        i += 1
    } else if a == "-h" || a == "--help" {
        print("""
        Usage: RockyEvaluator [recordings_dir] [--session <id>] [--enrollment <path>] [--compare] [--json]

        Replays saved landmark-only JSON recordings through RockyCore's GestureClassifier.
        Use --enrollment <path> to evaluate Personal mode, or --compare to print Standard vs Personal side by side.
        """)
        exit(0)
    } else if !a.hasPrefix("-") {
        dirURL = URL(fileURLWithPath: (a as NSString).expandingTildeInPath, isDirectory: true)
    }
    i += 1
}

if compareModes && enrollmentURL == nil {
    let defaultEnroll = appSupportDir().appendingPathComponent("enrollment.json")
    if FileManager.default.fileExists(atPath: defaultEnroll.path) {
        enrollmentURL = defaultEnroll
    }
}

let fm = FileManager.default
var recordings: [LandmarkRecording] = []
var loadErrors = 0

if fm.fileExists(atPath: dirURL.path) {
    let enumerator = fm.enumerator(at: dirURL, includingPropertiesForKeys: nil)
    let dec = JSONDecoder()
    while let url = enumerator?.nextObject() as? URL {
        guard url.pathExtension.lowercased() == "json" else { continue }
        do {
            let data = try Data(contentsOf: url)
            let rec = try dec.decode(LandmarkRecording.self, from: data)
            if let filter = sessionFilter, rec.sessionId != filter { continue }
            recordings.append(rec)
        } catch {
            loadErrors += 1
            fputs("Warning: skipped unreadable file \(url.lastPathComponent): \(error.localizedDescription)\n", stderr)
        }
    }
}
recordings.sort { $0.recordedAt < $1.recordedAt }

var profile: EnrollmentProfile? = nil
if let eURL = enrollmentURL {
    if let data = try? Data(contentsOf: eURL), let p = try? JSONDecoder().decode(EnrollmentProfile.self, from: data) {
        profile = p
    } else {
        fputs("Warning: could not load enrollment profile at \(eURL.path)\n", stderr)
    }
}

if compareModes {
    let stdReport = ReplayEvaluator(thresholds: .default, personalProfile: nil).evaluate(recordings)
    print("Directory: \(dirURL.path)")
    if loadErrors > 0 { print("Skipped \(loadErrors) unreadable file(s).") }
    print("\n--- STANDARD MODE (Phase 0 baseline) ---")
    print(stdReport.formatText())
    if let profile {
        let persReport = ReplayEvaluator(thresholds: .default, personalProfile: profile).evaluate(recordings)
        print("\n--- PERSONAL MODE (Phase 1 kNN, \(profile.samples.count) enrolled samples) ---")
        print(persReport.formatText())
    } else {
        print("\n--- PERSONAL MODE ---")
        print("No enrollment profile found at ~/Library/Application Support/Rocky/enrollment.json.")
    }
} else {
    let report = ReplayEvaluator(thresholds: .default, personalProfile: profile).evaluate(recordings)
    if emitJSON {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(report), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    } else {
        print("Directory: \(dirURL.path)")
        if let profile {
            print("Mode: Personal (\(profile.samples.count) enrolled samples)")
        } else {
            print("Mode: Standard (rule-based)")
        }
        if loadErrors > 0 { print("Skipped \(loadErrors) unreadable file(s).") }
        print("")
        print(report.formatText())
    }
}
