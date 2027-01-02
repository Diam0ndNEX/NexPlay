import Foundation
import MetricKit

/// 12.6.0: the crash and hang reports iOS itself makes. They arrive at a later start (sometimes a day later), go
/// into the app log as one line and into the logs ZIP as files.
final class SystemReports: NSObject, MXMetricManagerSubscriber {
    static let shared = SystemReports()

    private static let kept = 6

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SystemReports", isDirectory: true)
    }

    /// Newest last (the names are times).
    static var files: [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func start() {
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: SystemReports.folder, withIntermediateDirectories: true)
        for (index, payload) in payloads.enumerated() {
            let name = "report-\(Int(payload.timeStampEnd.timeIntervalSince1970))-\(index).json"
            try? payload.jsonRepresentation().write(to: SystemReports.folder.appendingPathComponent(name), options: .atomic)
            for crash in payload.crashDiagnostics ?? [] {
                let why = crash.terminationReason ?? "signal \(crash.signal?.intValue ?? 0), exception \(crash.exceptionType?.intValue ?? 0)"
                AppLog.log("system crash report: \(why)")
            }
            for hang in payload.hangDiagnostics ?? [] {
                AppLog.log("system hang report: \(Int(hang.hangDuration.converted(to: .seconds).value)) s without an answer")
            }
        }
        for old in SystemReports.files.dropLast(SystemReports.kept) { try? fm.removeItem(at: old) }
    }
}
