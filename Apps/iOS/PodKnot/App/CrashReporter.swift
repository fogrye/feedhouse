import CryptoKit
import Foundation
import MetricKit

/// Collects crash and hang reports, and daily performance metrics, without a third-party SDK.
///
/// - MetricKit delivers `MXCrashDiagnostic`s (exception type, signal, crashed thread's call stack) on the
///   launch after a crash. Frames are unsymbolicated `binary + offset`; resolve them with the build's dSYM.
/// - `MXHangDiagnostic`s (the main thread blocked for a while, with its stack) are kept the same way.
/// - Daily `MXMetricPayload`s are summarized into the diagnostics log (`PerformanceReport`).
/// - Uncaught Objective-C exceptions are also written synchronously as they happen, with their symbols.
///
/// Reports live in `Application Support/CrashReports/`, independent of the prototype `DiagnosticsLog`.
final class CrashReporter: NSObject, MXMetricManagerSubscriber, Sendable {
    let store: CrashReportStore

    init(store: CrashReportStore = .standard) {
        self.store = store
    }

    /// Call as early as possible in launch, and keep the reporter alive for the process lifetime.
    func start() {
        NSSetUncaughtExceptionHandler { exception in
            // The process terminates right after this returns, so write in place on this thread.
            CrashReportStore.standard.save(.uncaughtException(
                name: exception.name.rawValue,
                reason: exception.reason,
                symbols: exception.callStackSymbols
            ))
        }
        MXMetricManager.shared.add(self)
        // Payloads delivered while no subscriber was registered are otherwise lost. Saving is idempotent.
        receive(MXMetricManager.shared.pastDiagnosticPayloads)
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        receive(payloads)
    }

    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        let summaries = payloads.compactMap { PerformanceReport.summary(json: $0.jsonRepresentation()) }
        guard !summaries.isEmpty else { return }
        Task { @MainActor in
            for summary in summaries { Diagnostics.log(.performance, summary) }
        }
    }

    private nonisolated func receive(_ payloads: [MXDiagnosticPayload]) {
        let reports = payloads.flatMap { payload in
            (payload.crashDiagnostics ?? []).compactMap { diagnostic in
                CrashReport.metricKit(json: diagnostic.jsonRepresentation(), date: payload.timeStampEnd)
            } + (payload.hangDiagnostics ?? []).compactMap { diagnostic in
                CrashReport.metricKitHang(json: diagnostic.jsonRepresentation(), date: payload.timeStampEnd)
            }
        }
        guard !reports.isEmpty else { return }
        let store = store
        Task.detached(priority: .utility) {
            let saved = reports.filter { store.save($0) }
            guard !saved.isEmpty else { return }
            await MainActor.run {
                for report in saved { Diagnostics.log(.crash, "\(report.title) — \(report.subtitle)") }
            }
        }
    }
}

struct CrashReport: Codable, Identifiable, Sendable, Equatable {
    enum Source: String, Codable, Sendable { case metricKit, exception, hang }

    let id: String
    let source: Source
    let date: Date
    let title: String
    let subtitle: String
    /// Human-readable report followed by the raw payload; this is what gets shared.
    let detail: String

    static func uncaughtException(name: String, reason: String?, symbols: [String], date: Date = Date()) -> CrashReport {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let detail = (["PodKnot \(version) · iOS \(os)", "Uncaught exception: \(name)", "Reason: \(reason ?? "—")", "", "Call stack:"]
            + symbols).joined(separator: "\n")
        return CrashReport(
            id: "exception-\(stamp(date))-\(digest(detail))",
            source: .exception, date: date, title: name, subtitle: reason ?? "No reason", detail: detail
        )
    }

    /// Builds a report from `MXCrashDiagnostic.jsonRepresentation()`. Keys are read defensively because
    /// MetricKit's JSON layout isn't formally documented.
    static func metricKit(json: Data, date: Date) -> CrashReport? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        let meta = root["diagnosticMetaData"] as? [String: Any] ?? [:]
        let exception = (meta["objectiveCexceptionReason"] ?? meta["exceptionReason"]) as? [String: Any]
        let reason = (exception?["composedMessage"] as? String) ?? (meta["terminationReason"] as? String)
        let kind = [
            (meta["exceptionType"] as? Int).map { machExceptionName($0) },
            (meta["signal"] as? Int).map { signalName($0) },
        ].compactMap { $0 }.joined(separator: " / ")
        let title = (exception?["exceptionName"] as? String) ?? (kind.isEmpty ? "Crash" : kind)
        let frames = crashedThreadFrames(root["callStackTree"] as? [String: Any])

        var lines = [
            "PodKnot \(meta["appVersion"] as? String ?? "?") (\(meta["appBuildVersion"] as? String ?? "?"))"
                + " · \(meta["osVersion"] as? String ?? "unknown OS")",
            "Crashed: \(kind.isEmpty ? "unknown" : kind)",
        ]
        if let reason { lines.append("Reason: \(reason)") }
        lines += ["", "Crashed thread (unsymbolicated):"]
        lines += frames.isEmpty ? ["  unavailable"] : frames.enumerated().map { "\($0.offset)\t\($0.element)" }
        let raw = (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? String(decoding: json, as: UTF8.self)
        lines += ["", "--- MetricKit payload ---", raw]

        return CrashReport(
            id: "metrickit-\(stamp(date))-\(digest(raw))",
            source: .metricKit, date: date, title: title,
            subtitle: reason ?? frames.first ?? "No details", detail: lines.joined(separator: "\n")
        )
    }

    /// Builds a report from `MXHangDiagnostic.jsonRepresentation()`: how long the main thread was blocked and
    /// where. It has the crash report's layout, so it reuses that parser.
    static func metricKitHang(json: Data, date: Date) -> CrashReport? {
        guard let report = metricKit(json: json, date: date),
              let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        let meta = root["diagnosticMetaData"] as? [String: Any] ?? [:]
        let duration = meta["hangDuration"] as? String ?? "unknown duration"
        let frames = crashedThreadFrames(root["callStackTree"] as? [String: Any])
        return CrashReport(
            id: "hang-\(report.id)", source: .hang, date: date, title: "Hang \(duration)",
            subtitle: frames.first ?? "No details",
            detail: report.detail
                .replacingOccurrences(of: "Crashed: unknown", with: "Main thread blocked for \(duration)")
                .replacingOccurrences(of: "Crashed thread (unsymbolicated):", with: "Blocked thread (unsymbolicated):")
        )
    }

    /// Follows the attributed thread's first-child chain, innermost frame first.
    static func crashedThreadFrames(_ tree: [String: Any]?) -> [String] {
        let stacks = tree?["callStacks"] as? [[String: Any]] ?? []
        let thread = stacks.first { $0["threadAttributed"] as? Bool == true } ?? stacks.first
        var frame = (thread?["callStackRootFrames"] as? [[String: Any]])?.first
        var frames: [String] = []
        while let current = frame, frames.count < 256 {
            let binary = current["binaryName"] as? String ?? "???"
            let offset = (current["offsetIntoBinaryTextSegment"] as? Int).map { String(format: "0x%llx", $0) } ?? "?"
            frames.append("\(binary) + \(offset)")
            frame = (current["subFrames"] as? [[String: Any]])?.first
        }
        return frames
    }

    private static func machExceptionName(_ type: Int) -> String {
        [1: "EXC_BAD_ACCESS", 2: "EXC_BAD_INSTRUCTION", 3: "EXC_ARITHMETIC", 5: "EXC_SOFTWARE",
         6: "EXC_BREAKPOINT", 10: "EXC_CRASH", 11: "EXC_RESOURCE", 12: "EXC_GUARD"][type] ?? "EXC_\(type)"
    }

    private static func signalName(_ signal: Int) -> String {
        [4: "SIGILL", 5: "SIGTRAP", 6: "SIGABRT", 8: "SIGFPE", 9: "SIGKILL", 10: "SIGBUS",
         11: "SIGSEGV", 13: "SIGPIPE"][signal] ?? "signal \(signal)"
    }

    private static func stamp(_ date: Date) -> String {
        String(Int(date.timeIntervalSince1970))
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}

/// One JSON file per report. File names are content-derived, so re-delivered payloads don't duplicate.
struct CrashReportStore: Sendable {
    static let standard = CrashReportStore(directory: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("CrashReports", isDirectory: true))

    let directory: URL

    /// Returns `false` when the report was already stored.
    @discardableResult
    func save(_ report: CrashReport) -> Bool {
        let url = fileURL(report.id)
        guard !FileManager.default.fileExists(atPath: url.path),
              let data = try? JSONEncoder().encode(report) else { return false }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    func load() -> [CrashReport] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(CrashReport.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }

    func delete(_ report: CrashReport) {
        try? FileManager.default.removeItem(at: fileURL(report.id))
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func fileURL(_ id: String) -> URL {
        directory.appendingPathComponent("\(id).json")
    }
}
