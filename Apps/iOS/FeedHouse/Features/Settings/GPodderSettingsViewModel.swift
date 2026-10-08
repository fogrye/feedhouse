import Foundation
import Observation
import FeedHouseCore

@MainActor @Observable
final class GPodderSettingsViewModel {
    var serverURL = ""
    var username = ""
    var secret = ""
    var showingError = false
    private(set) var domainStatuses: [SyncDomainStatus] = []
    private(set) var statusLoadError: String?
    var isEditingConnection = false

    func refreshStatuses(from library: LibraryStore) async {
        do {
            domainStatuses = try await library.syncDomainStatuses()
            statusLoadError = nil
        } catch {
            statusLoadError = error.localizedDescription
        }
    }

    func connect(sync: GPodderSyncService, library: LibraryStore) {
        guard let url = validServerURL else { return }
        let enteredUsername = username
        let enteredSecret = secret
        Task {
            await sync.connect(serverURL: url, username: enteredUsername, secret: enteredSecret)
            await refreshStatuses(from: library)
            showingError = sync.errorMessage != nil
            if sync.errorMessage == nil { isEditingConnection = false }
        }
    }

    func testConnection(sync: GPodderSyncService) {
        guard let url = validServerURL else { return }
        let enteredUsername = username
        let enteredSecret = secret
        Task {
            await sync.testConnection(serverURL: url, username: enteredUsername, secret: enteredSecret)
            showingError = sync.errorMessage != nil
        }
    }

    func syncNow(sync: GPodderSyncService, library: LibraryStore) {
        Task {
            await sync.syncNow()
            await refreshStatuses(from: library)
        }
    }

    func repairNow(sync: GPodderSyncService, library: LibraryStore) {
        Task {
            await sync.repairNow()
            await refreshStatuses(from: library)
        }
    }

    func changeServer(_ configuration: GPodderConfiguration) {
        serverURL = configuration.serverURL.absoluteString
        username = configuration.username
        secret = ""
        isEditingConnection = true
    }

    func disconnect(sync: GPodderSyncService) {
        Task {
            await sync.disconnect()
            domainStatuses = []
            secret = ""
        }
    }

    func status(for domain: GPodderSyncDomain) -> SyncDomainStatus? {
        domainStatuses.first { $0.domain == domain }
    }

    func isSetupBusy(sync: GPodderSyncService) -> Bool {
        sync.isConnecting || sync.isSyncingSubscriptions || sync.isSyncingPlayback
    }

    var hasValidCredentials: Bool {
        validServerURL != nil && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var validServerURL: URL? {
        guard let url = URL(string: serverURL), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil,
              url.user == nil, url.password == nil else {
            return nil
        }
        return url
    }

    func healthError(sync: GPodderSyncService) -> String? {
        sync.errorMessage ?? domainStatuses.compactMap(\.errorMessage).first
    }

    var lastSuccessfulSyncStatus: String {
        guard domainStatuses.count == 2,
              let subscription = status(for: .subscriptions)?.lastSuccessfulAt,
              let playback = status(for: .playback)?.lastSuccessfulAt else {
            return "Never"
        }
        return min(subscription, playback).formatted(.relative(presentation: .named))
    }

    func workSummary(for status: SyncDomainStatus?) -> String {
        guard let status else { return "—" }
        var parts: [String] = []
        if status.pendingCount > 0 { parts.append("\(status.pendingCount) to upload") }
        if status.blockedCount > 0 { parts.append("\(status.blockedCount) blocked") }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        return status.lastSuccessfulAt == nil ? "Not synced" : "Up to date"
    }
}
