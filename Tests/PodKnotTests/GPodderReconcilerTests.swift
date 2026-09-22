import XCTest
@testable import PodKnot

final class GPodderReconcilerTests: XCTestCase {
    func testNewerRemoteActionWinsAndNewerLocalActionStaysQueued() {
        let local = pending(action(timestamp: 20, action: "play", position: 12))
        let olderRemote = action(timestamp: 19, action: "play", position: 30)
        let newerRemote = action(timestamp: 21, action: "play", position: 30)

        let localWins = GPodderReconciler.reconcile(
            remoteActions: [olderRemote],
            pendingActions: [local],
            deviceID: "phone"
        )
        XCTAssertTrue(localWins.remoteActions.isEmpty)
        XCTAssertTrue(localWins.acknowledgedLocalActions.isEmpty)
        XCTAssertTrue(localWins.supersededLocalActions.isEmpty)

        let remoteWins = GPodderReconciler.reconcile(
            remoteActions: [newerRemote],
            pendingActions: [local],
            deviceID: "phone"
        )
        XCTAssertEqual(remoteWins.remoteActions, [newerRemote])
        XCTAssertTrue(remoteWins.acknowledgedLocalActions.isEmpty)
        XCTAssertEqual(remoteWins.supersededLocalActions, [local])
    }

    func testExactSameDeviceActionAcknowledgesLocalOutbox() {
        let local = pending(action(timestamp: 20, action: "play", position: 12))
        let remote = action(timestamp: 20, action: "play", position: 12, device: "phone")

        let result = GPodderReconciler.reconcile(
            remoteActions: [remote],
            pendingActions: [local],
            deviceID: "phone"
        )

        XCTAssertTrue(result.remoteActions.isEmpty)
        XCTAssertEqual(result.acknowledgedLocalActions, [local])
        XCTAssertTrue(result.supersededLocalActions.isEmpty)
    }

    func testStrippedNonPlayEchoAcknowledgesLocalOutbox() {
        let local = pending(action(timestamp: 20, action: "download", position: 12, started: 3, total: 100))
        let remote = action(timestamp: 20, action: "download", device: "phone")

        let result = GPodderReconciler.reconcile(
            remoteActions: [remote],
            pendingActions: [local],
            deviceID: "phone"
        )

        XCTAssertTrue(result.remoteActions.isEmpty)
        XCTAssertEqual(result.acknowledgedLocalActions, [local])
        XCTAssertTrue(result.supersededLocalActions.isEmpty)
    }

    func testNextcloudNewEchoAsPlayWithoutDeviceAcknowledgesLocalOutbox() {
        let local = pending(action(timestamp: 20, action: "new", position: 12, started: 3, total: 100))
        let remote = action(timestamp: 20, action: "play", position: 0, started: 3, total: 100)

        let result = GPodderReconciler.reconcile(
            remoteActions: [remote],
            pendingActions: [local],
            deviceID: "phone"
        )

        XCTAssertTrue(result.remoteActions.isEmpty)
        XCTAssertEqual(result.acknowledgedLocalActions, [local])
        XCTAssertTrue(result.supersededLocalActions.isEmpty)
    }

    func testPlaybackAndDownloadActionsReconcileIndependently() {
        let played = pending(action(timestamp: 20, action: "play", position: 12))
        let downloaded = pending(action(timestamp: 20, action: "download"))
        let remotePlay = action(timestamp: 21, action: "play", position: 30)
        let remoteDownload = action(timestamp: 20, action: "download", device: "phone")

        let result = GPodderReconciler.reconcile(
            remoteActions: [remotePlay, remoteDownload],
            pendingActions: [played, downloaded],
            deviceID: "phone"
        )

        XCTAssertEqual(result.remoteActions, [remotePlay])
        XCTAssertEqual(result.acknowledgedLocalActions, [downloaded])
        XCTAssertEqual(result.supersededLocalActions, [played])
    }

    func testStagedDownloadDoesNotShadowRemotePlayback() {
        let remote = action(timestamp: 22, action: "play", position: 30)
        let staged = action(timestamp: 21, action: "download")

        let result = GPodderReconciler.reconcile(
            remoteActions: [remote],
            pendingActions: [],
            stagedActions: [staged],
            deviceID: "phone"
        )

        XCTAssertEqual(result.remoteActions, [remote])
    }

    func testStagedPlaybackActionShadowsRemoteActionWithoutSettlingPendingAction() {
        let pending = pending(action(timestamp: 20, position: 12))
        let staged = action(timestamp: 21, position: 20)
        let remote = action(timestamp: 22, position: 30)

        let result = GPodderReconciler.reconcile(
            remoteActions: [remote],
            pendingActions: [pending],
            stagedActions: [staged],
            deviceID: "phone"
        )

        XCTAssertTrue(result.remoteActions.isEmpty)
        XCTAssertTrue(result.acknowledgedLocalActions.isEmpty)
        XCTAssertTrue(result.supersededLocalActions.isEmpty)
    }

    func testTimestampTiePrefersCompletionThenPosition() {
        let partial = action(timestamp: 20, action: "play", position: 90, total: 100)
        let complete = action(timestamp: 20, action: "play", position: 95, total: 100)
        let laterPosition = action(timestamp: 20, action: "play", position: 94, total: 200)

        let completed = GPodderReconciler.reconcile(
            remoteActions: [partial, complete],
            pendingActions: [],
            deviceID: "phone"
        )
        XCTAssertEqual(completed.remoteActions, [complete])

        let positioned = GPodderReconciler.reconcile(
            remoteActions: [partial, laterPosition],
            pendingActions: [],
            deviceID: "phone"
        )
        XCTAssertEqual(positioned.remoteActions, [laterPosition])
    }

    func testTimestampTieUsesStableIdentifier() {
        let first = action(timestamp: 20, position: 12, device: "a")
        let second = action(timestamp: 20, position: 12, device: "b")

        let result = GPodderReconciler.reconcile(
            remoteActions: [second, first],
            pendingActions: [],
            deviceID: "phone"
        )

        XCTAssertEqual(result.remoteActions, [first])
    }

    func testDownloadActionsDoNotSettlePendingPlayback() {
        let played = pending(action(timestamp: 20, action: "play"))
        let new = pending(action(
            timestamp: 20,
            episode: "https://cdn.test/new.mp3",
            action: "new"
        ))
        let result = GPodderReconciler.reconcile(
            remoteActions: [
                action(timestamp: 21, action: "download"),
                action(
                    timestamp: 21,
                    episode: "https://cdn.test/new.mp3",
                    action: "delete"
                )
            ],
            pendingActions: [played, new],
            deviceID: "phone"
        )

        XCTAssertTrue(result.remoteActions.isEmpty)
        XCTAssertTrue(result.acknowledgedLocalActions.isEmpty)
        XCTAssertTrue(result.supersededLocalActions.isEmpty)
    }

    func testGuidlessRemoteActionDoesNotOverrideNewerPendingActionWithSameEnclosure() {
        let local = pending(action(timestamp: 20, guid: "guid", action: "new"))
        let remote = action(timestamp: 19, guid: nil, action: "play")
        let result = GPodderReconciler.reconcile(
            remoteActions: [remote],
            pendingActions: [local],
            deviceID: "phone"
        )

        XCTAssertTrue(result.remoteActions.isEmpty)
        XCTAssertTrue(result.acknowledgedLocalActions.isEmpty)
        XCTAssertTrue(result.supersededLocalActions.isEmpty)
    }

    func testGuidlessRemoteActionAcknowledgesPendingActionWithSameEnclosure() {
        let local = pending(action(timestamp: 20, guid: "guid", position: 12))
        let remote = action(timestamp: 20, guid: nil, position: 12, device: "phone")
        let result = GPodderReconciler.reconcile(
            remoteActions: [remote],
            pendingActions: [local],
            deviceID: "phone"
        )

        XCTAssertTrue(result.remoteActions.isEmpty)
        XCTAssertEqual(result.acknowledgedLocalActions, [local])
        XCTAssertTrue(result.supersededLocalActions.isEmpty)
    }

    func testUsesPodcastGuidIdentityOtherwiseEpisodeIdentity() {
        let localByGUID = pending(action(timestamp: 20, guid: "guid", episode: "https://cdn.test/old.mp3"))
        let remoteByGUID = action(timestamp: 21, guid: "guid", episode: "https://cdn.test/new.mp3")
        let localByEpisode = pending(action(timestamp: 20, guid: nil, episode: "https://cdn.test/same.mp3"))
        let remoteByEpisode = action(timestamp: 21, guid: nil, episode: "https://cdn.test/same.mp3")

        let result = GPodderReconciler.reconcile(
            remoteActions: [remoteByGUID, remoteByEpisode],
            pendingActions: [localByGUID, localByEpisode],
            deviceID: "phone"
        )

        XCTAssertEqual(result.remoteActions.count, 2)
        XCTAssertTrue(result.remoteActions.contains(remoteByGUID))
        XCTAssertTrue(result.remoteActions.contains(remoteByEpisode))
    }

    private func pending(_ action: GPodderEpisodeAction) -> GPodderPendingEpisodeAction {
        GPodderPendingEpisodeAction(eventID: UUID().uuidString, generation: 1, action: action)
    }

    private func action(
        timestamp: Int,
        guid: String? = "guid",
        episode: String = "https://cdn.test/episode.mp3",
        action: String = "play",
        position: Int? = nil,
        started: Int? = nil,
        total: Int? = nil,
        device: String? = nil
    ) -> GPodderEpisodeAction {
        GPodderEpisodeAction(
            podcast: "https://podcasts.test/feed.xml",
            episode: episode,
            guid: guid,
            action: action,
            timestamp: timestamp,
            position: position,
            started: started,
            total: total,
            device: device
        )
    }
}
