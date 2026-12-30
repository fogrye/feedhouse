import FeedHouseCore
import Foundation
import Observation
import OSLog

/// Prototype-only window into maintenance internals (scheduling, feeds, sync, notifications).
///
/// Removal: delete `Features/Diagnostics/` and every `Diagnostics.` / `DiagnosticsLog.` call site
/// (`grep -rn "Diagnostics" Apps/iOS`). Nothing else depends on it.
enum Diagnostics {
    /// Single gate. Kept independent of DEBUG so device and TestFlight builds can report too.
    static let isEnabled = true

    enum Category: String, Codable, Sendable, CaseIterable {
        case lifecycle, schedule, feeds, sync, notifications, background, crash, transcripts, performance, companion
    }

    @MainActor
    static func log(_ category: Category, _ message: @autoclosure () -> String) {
        guard isEnabled else { return }
        let message = message()
        DiagnosticsLog.shared.append(category, message)
        // Also to the unified log, so device runs can be read from the Mac. Sync messages can carry server
        // details and interpolated errors can carry URLs, so those stay private there.
        let logger = Logger(subsystem: AppIdentifier.base, category: category.rawValue)
        if category == .sync || message.contains("://") {
            logger.notice("\(message, privacy: .private)")
        } else {
            logger.notice("\(message, privacy: .public)")
        }
    }
}

/// Capped event log persisted to disk, so background launches can be inspected after the fact.
@MainActor @Observable
final class DiagnosticsLog {
    struct Entry: Codable, Identifiable, Sendable {
        var id = UUID()
        let date: Date
        let category: Diagnostics.Category
        let message: String
    }

    static let shared = DiagnosticsLog()

    private(set) var entries: [Entry] = []
    private(set) var nextRefresh: Date?
    private(set) var nextRepair: Date?
    @ObservationIgnored weak var environment: MaintenanceEnvironment?
    @ObservationIgnored private let capacity: Int
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let writer = DispatchQueue(label: "FeedHouse.diagnostics.log", qos: .utility)

    init(capacity: Int = 500, fileURL: URL? = DiagnosticsLog.defaultFileURL) {
        self.capacity = capacity
        self.fileURL = fileURL
        guard Diagnostics.isEnabled, let fileURL, let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = Array(stored.suffix(capacity))
    }

    func append(_ category: Diagnostics.Category, _ message: String, at date: Date = Date()) {
        // Interpolated errors carry the failing address, and the log can be shared.
        entries.append(Entry(date: date, category: category, message: ProxiedFeedURL.redacted(message)))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        persist()
    }

    func recordSchedule(refresh: Date?, repair: Date?) {
        guard Diagnostics.isEnabled, refresh != nextRefresh || repair != nextRepair else { return }
        nextRefresh = refresh
        nextRepair = repair
    }

    func clear() {
        entries.removeAll()
        persist()
    }

    var exportText: String {
        // Entries written before addresses were redacted can still be in the log.
        ProxiedFeedURL.redacted(
            entries.map { "\($0.date.formatted(.iso8601)) [\($0.category.rawValue)] \($0.message)" }
                .joined(separator: "\n")
        )
    }

    private func persist() {
        guard let fileURL, let data = try? JSONEncoder().encode(entries) else { return }
        writer.async {
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    nonisolated static var defaultFileURL: URL? {
        URL.applicationSupportDirectory.appendingPathComponent("Diagnostics/maintenance-log.json")
    }
}

extension MaintenanceEnvironmentSnapshot {
    var diagnosticSummary: String {
        var parts = ["\(execution)", "\(power)"]
        if lowPowerMode { parts.append("low power") }
        parts.append(networkSatisfied ? "online" : "offline")
        if networkExpensive { parts.append("expensive") }
        if networkConstrained { parts.append("constrained") }
        return parts.joined(separator: " · ")
    }
}
