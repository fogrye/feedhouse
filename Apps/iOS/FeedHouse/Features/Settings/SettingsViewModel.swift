import Foundation
import Observation
import FeedHouseCore

@MainActor @Observable
final class SettingsViewModel {
    func gPodderServerStatus(for sync: GPodderSyncService) -> String {
        if sync.isConnecting { return "Connecting…" }
        guard sync.isConfigured else { return "Not configured" }
        if sync.isSyncingSubscriptions || sync.isSyncingPlayback { return "Syncing…" }
        if sync.errorMessage != nil { return "Configured · Sync unavailable" }
        return sync.configuration?.serverURL.host ?? "Configured"
    }

}
