import FeedHouseCore
import Foundation
import Observation

/// Transient state of the Group Settings screen: the delete confirmation, the Manage Podcasts sheet and the
/// progress of the bulk alerts change. The settings themselves live in `GroupLibrary`.
@MainActor @Observable
final class GroupSettingsViewModel {
    var showsManagePodcasts = false
    var showsDeleteConfirmation = false
    var alertsChangeFailed = false
    var alertsPermissionDenied = false
    private(set) var isChangingAlerts = false

    /// Turns New Episode Alerts on or off for every followed member. Turning them on asks for permission the
    /// first time; a refusal in iOS Settings is reported, like the Following menu does.
    func setAlerts(
        _ enabled: Bool,
        for feedIDs: [FeedID],
        notifications: EpisodeNotificationService,
        refresh: FeedRefreshService
    ) {
        guard !isChangingAlerts, !feedIDs.isEmpty else { return }
        isChangingAlerts = true
        Task {
            var denied = false
            do {
                for feedID in feedIDs {
                    let permission = try await notifications.setEnabled(enabled, for: feedID)
                    if enabled && permission == .denied { denied = true }
                }
            } catch {
                alertsChangeFailed = true
                isChangingAlerts = false
                return
            }
            isChangingAlerts = false
            guard enabled else { return }
            if denied { alertsPermissionDenied = true }
            // Episodes already out when alerts start are the baseline, not news.
            for feedID in feedIDs {
                _ = await refresh.refresh(feedID: feedID, reason: .notificationBaseline)
            }
        }
    }
}
