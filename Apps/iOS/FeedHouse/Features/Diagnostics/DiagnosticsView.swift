import FeedHouseCore
import SwiftUI

/// Prototype-only internals screen. See `Diagnostics` for removal instructions.
struct DiagnosticsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(GPodderSyncService.self) private var sync
    @Environment(FeedRefreshService.self) private var feeds
    @Environment(EpisodeNotificationService.self) private var notifications
    @AppStorage(NotificationPreferences.enabledPodcastsKey) private var notificationPodcastsData = Data()

    @State private var account: SyncAccountSnapshot?
    @State private var statuses: [SyncDomainStatus] = []
    @State private var pendingAlerts = 0
    @State private var category: Diagnostics.Category?
    @State private var isRunning = false
    private let log = DiagnosticsLog.shared

    var body: some View {
        List {
            liveSection
            if account != nil { syncSection }
            feedSection
            actionSection
            logSection
        }
        .font(.footnote)
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        // Live state is re-read whenever a new event is logged.
        .task(id: log.entries.last?.id) { await reload() }
    }

    private var liveSection: some View {
        Section("Now") {
            row("Environment", log.environment?.snapshot.diagnosticSummary ?? "—")
            row("Next check", relative(log.nextRefresh, none: "not scheduled"))
            row("Next repair", relative(log.nextRepair, none: "not scheduled"))
            row("Alerts", "\(permissionLabel) · \(pendingAlerts) pending")
        }
    }

    private var syncSection: some View {
        Section("Sync") {
            if let account {
                row("Server", account.serverKindRaw ?? "unknown — incremental pulls blocked")
                row("Action cursor", account.actionCursorSupported == false
                    ? "unsupported — imports wait for repair" : "supported")
                row("Full repair", account.needsFullRepair ? "needed" : "last \(relative(account.lastFullActionPull))")
            }
            ForEach(statuses, id: \.domain.rawValue) { status in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(status.domain.rawValue.capitalized).fontWeight(.semibold)
                        Spacer()
                        Text(relative(status.lastSuccessfulAt)).foregroundStyle(.secondary)
                    }
                    Text("pending \(status.pendingCount) · blocked \(status.blockedCount) · failures \(status.failureCount)"
                        + (status.retryAt.map { " · retry \(relative($0))" } ?? ""))
                        .foregroundStyle(.secondary)
                    if let error = status.errorMessage {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
        }
    }

    private var feedSection: some View {
        Section("Feeds") {
            let notifyingPodcasts = NotificationPreferences.decode(notificationPodcastsData) ?? []
            ForEach(library.podcasts, id: \.feedID) { podcast in
                let notifies = notifyingPodcasts.contains(podcast.podcastGUID)
                let schedule = library.feedSchedules[podcast.feedID]
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: notifies ? "bell.fill" : "bell.slash")
                        .foregroundStyle(notifies ? Color.accentColor : .secondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(podcast.title).lineLimit(1)
                        Text("checked \(relative(schedule?.lastCheckedAt)) · \(nextAttempt(schedule?.nextAttemptAt))")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var actionSection: some View {
        Section {
            Button("Check All Feeds Now") {
                run { _ = await feeds.refreshDueFeeds(reason: .manual) }
            }
            if sync.isConfigured {
                Button("Sync Now") { run { await sync.syncNow() } }
            }
            NavigationLink("Crash Reports") { CrashReportsView() }
        }
        .disabled(isRunning)
    }

    private var logSection: some View {
        Section {
            ForEach(filteredEntries.reversed()) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.date.formatted(date: .omitted, time: .standard))
                        Text(entry.category.rawValue)
                            .padding(.horizontal, 4)
                            .background(.quaternary, in: .rect(cornerRadius: 3))
                    }
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    Text(entry.message).font(.caption.monospaced())
                }
            }
        } header: {
            HStack {
                Text("Events")
                Spacer()
                Menu(category?.rawValue ?? "All") {
                    Button("All") { category = nil }
                    ForEach(Diagnostics.Category.allCases, id: \.self) { item in
                        Button(item.rawValue) { category = item }
                    }
                }
                .textCase(nil)
                ShareLink(item: log.exportText) { Image(systemName: "square.and.arrow.up") }
                Button(role: .destructive) { log.clear() } label: { Image(systemName: "trash") }
            }
        }
    }

    private var filteredEntries: [DiagnosticsLog.Entry] {
        guard let category else { return log.entries }
        return log.entries.filter { $0.category == category }
    }

    private var permissionLabel: String {
        switch notifications.permissionStatus {
        case .authorized: "allowed"
        case .provisional, .ephemeral: "provisional"
        case .denied: "denied"
        default: "not requested"
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).multilineTextAlignment(.trailing) }
    }

    private func relative(_ date: Date?, none: String = "never") -> String {
        guard let date else { return none }
        return date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
    }

    private func nextAttempt(_ date: Date?) -> String {
        guard let date else { return "due now" }
        guard date < .now else { return "next \(relative(date))" }
        let late = Duration.seconds(Date.now.timeIntervalSince(date))
        return "overdue " + late.formatted(.units(allowed: [.days, .hours, .minutes, .seconds],
                                                  width: .abbreviated, maximumUnitCount: 1))
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        isRunning = true
        Task {
            await work()
            isRunning = false
        }
    }

    private func reload() async {
        account = try? await library.syncAccount()
        statuses = (try? await library.syncDomainStatuses()) ?? []
        pendingAlerts = (try? await library.pendingNotificationCandidates(enabledFeeds: notifications.enabledFeeds).count) ?? 0
        await notifications.authorizationStatus()
    }
}

#if DEBUG
#Preview("Diagnostics") {
    PreviewHost { _ in
        NavigationStack { DiagnosticsView() }
    }
}
#endif
