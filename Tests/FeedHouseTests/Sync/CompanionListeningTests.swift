import CryptoKit
import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

final class CompanionListeningTests: XCTestCase {
    private let firstPass = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
    private let secondPass = UUID(uuidString: "00000000-0000-0000-0000-000000000022")!

    private func state(_ pass: UUID, started: Date, updated: Date,
                       position: TimeInterval, furthest: TimeInterval,
                       played: Bool = false) -> ListeningState {
        ListeningState(passID: pass, passStartedAt: started, position: position,
                       furthestPosition: furthest, isPlayed: played,
                       completedAt: played ? updated : nil, updatedAt: updated)
    }

    func testBackwardSeekBeatsPriorProgressAndStaleAndDuplicateCannotRewindIt() {
        let start = Date(timeIntervalSince1970: 1_000)
        let old = state(firstPass, started: start, updated: start.addingTimeInterval(10),
                        position: 200, furthest: 200)
        let sought = state(firstPass, started: start, updated: start.addingTimeInterval(20),
                           position: 35, furthest: 200)
        let merged = CompanionListeningRules.merge(local: old, incoming: sought)
        XCTAssertEqual(merged?.position, 35)
        XCTAssertEqual(merged?.furthestPosition, 200)
        XCTAssertNil(CompanionListeningRules.merge(local: merged!, incoming: sought))
        XCTAssertNil(CompanionListeningRules.merge(local: merged!, incoming: old))
    }

    func testIndependentlyImportedInitialPassesExchangeProgressWithoutCallingCheckpointAReset() {
        let initial = ListeningState(passID: firstPass)
        let time = Date(timeIntervalSince1970: 1_000)
        let watchCheckpoint = ListeningState(
            passID: secondPass, position: 80, furthestPosition: 80, updatedAt: time
        )
        let merged = CompanionListeningRules.merge(local: initial, incoming: watchCheckpoint)
        XCTAssertEqual(merged?.passID, firstPass)
        XCTAssertEqual(merged?.position, 80)
        let phoneSeek = ListeningState(
            passID: firstPass, position: 12, furthestPosition: 80,
            updatedAt: time.addingTimeInterval(10), lastLocalSeekAt: time.addingTimeInterval(10)
        )
        let onWatch = CompanionListeningRules.merge(local: watchCheckpoint, incoming: phoneSeek)
        XCTAssertEqual(onWatch?.passID, secondPass)
        XCTAssertEqual(onWatch?.position, 12)
        XCTAssertEqual(onWatch?.furthestPosition, 80)
        let reset = ListeningState(
            passID: firstPass, passStartedAt: time.addingTimeInterval(20),
            updatedAt: time.addingTimeInterval(20)
        )
        let restarted = CompanionListeningRules.merge(local: onWatch!, incoming: reset)
        XCTAssertEqual(restarted?.passID, firstPass)
        XCTAssertEqual(restarted?.furthestPosition, 0)
        XCTAssertNil(CompanionListeningRules.merge(
            local: restarted!,
            incoming: ListeningState(
                passID: secondPass, position: 100, furthestPosition: 100,
                updatedAt: time.addingTimeInterval(30)
            )
        ))
    }

    func testRestartClearsPlayedAndRejectsOlderPassEvenWithLaterCheckpointTimestamp() {
        let start = Date(timeIntervalSince1970: 1_000)
        let completed = state(firstPass, started: start, updated: start.addingTimeInterval(20),
                              position: 200, furthest: 200, played: true)
        let reset = state(secondPass, started: start.addingTimeInterval(30),
                          updated: start.addingTimeInterval(30), position: 0, furthest: 0)
        let merged = CompanionListeningRules.merge(local: completed, incoming: reset)
        XCTAssertEqual(merged?.position, 0)
        XCTAssertEqual(merged?.furthestPosition, 0)
        XCTAssertEqual(merged?.isPlayed, false)
        let delayed = state(firstPass, started: start, updated: start.addingTimeInterval(40),
                            position: 190, furthest: 200, played: true)
        XCTAssertNil(CompanionListeningRules.merge(local: merged!, incoming: delayed))
    }

    /// A Watch that missed the iPhone's progress (its copy stopped at 580 s while the iPhone listened on to 1000 s)
    /// sends a newer checkpoint from its old place: the iPhone keeps its place, and its furthest.
    func testStaleCopyCheckpointDoesNotRewindProgressItNeverSaw() {
        let time = Date(timeIntervalSince1970: 10_000)
        let phone = ListeningState(passID: firstPass, position: 1_000, furthestPosition: 1_000,
                                   updatedAt: time)
        let staleWatch = ListeningState(passID: secondPass, position: 600, furthestPosition: 600,
                                        updatedAt: time.addingTimeInterval(300),
                                        lastLocalSeekAt: time.addingTimeInterval(-200))
        let merged = CompanionListeningRules.merge(local: phone, incoming: staleWatch)
        XCTAssertEqual(merged?.position, 1_000)
        XCTAssertEqual(merged?.furthestPosition, 1_000)
        XCTAssertEqual(merged?.updatedAt, time.addingTimeInterval(300))
    }

    /// The same stale copy moved on deliberately: a seek made after the iPhone's state counts, and a Watch that
    /// played on past the iPhone's place counts too.
    func testStaleCopyStillMovesTheCursorAfterASeekOrPastThePhone() {
        let time = Date(timeIntervalSince1970: 10_000)
        let phone = ListeningState(passID: firstPass, position: 1_000, furthestPosition: 1_000,
                                   updatedAt: time)
        let sought = ListeningState(passID: secondPass, position: 120, furthestPosition: 600,
                                    updatedAt: time.addingTimeInterval(300),
                                    lastLocalSeekAt: time.addingTimeInterval(290))
        XCTAssertEqual(CompanionListeningRules.merge(local: phone, incoming: sought)?.position, 120)
        let playedOn = ListeningState(passID: secondPass, position: 1_400, furthestPosition: 1_400,
                                      updatedAt: time.addingTimeInterval(300))
        XCTAssertEqual(CompanionListeningRules.merge(local: phone, incoming: playedOn)?.position, 1_400)
    }

    /// The incident on a real pair: the Watch held the episode at 580 s, the iPhone had listened on to 1000 s and
    /// paused, then the Watch handed off from its own place. The iPhone starts at 1000 s, not 600 s.
    @MainActor
    func testTakeoverFromAStaleWatchCopyKeepsTheIPhonesPlace() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/stale.xml")!
        let outcome = try await library.follow(Podcast(
            requestedURL: url, effectiveURL: url, title: "Stale",
            episodes: [Episode(guid: "episode", title: "Episode",
                               enclosureURL: URL(string: "https://example.com/episode.mp3")!, duration: 7_456)]
        ))
        let episode = EpisodeID(feedID: outcome.feedID, guid: "episode")
        let phoneTime = Date().addingTimeInterval(-60)
        let phonePass = try XCTUnwrap(library.episode(id: episode)).listening.passID
        _ = try await library.applyCompanionListening(.init(episodeID: episode, state: ListeningState(
            passID: phonePass, position: 1_000, furthestPosition: 1_000, updatedAt: phoneTime
        ))) { nil }
        XCTAssertEqual(library.episode(id: episode)?.listening.position, 1_000)

        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: library, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let phone = PhoneCompanion(library: library, player: proxy, controller: controller)
        let watchCopy = ListeningState(
            passID: UUID(), position: 580, furthestPosition: 580,
            updatedAt: phoneTime.addingTimeInterval(-600), lastLocalSeekAt: phoneTime.addingTimeInterval(-800)
        )
        await phone.receive(CompanionPlaybackSession(
            episodeID: episode, queue: [], changedAt: phoneTime.addingTimeInterval(-600), listening: watchCopy
        ))

        let takeover = Task { await phone.execute(.takeOverIfIdle(episode, 600)) }
        while engine.currentIdentity?.episodeID != episode { await Task.yield() }
        let start = engine.commands.reversed().lazy.compactMap { command -> TimeInterval? in
            guard case .replace(_, let position, _, _) = command else { return nil }
            return position
        }.first
        XCTAssertEqual(start, 1_000)
        let clock = Task {
            var time = start ?? 0
            while !Task.isCancelled {
                time += 0.5
                engine.emitTime(time)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let reply = await takeover.value
        clock.cancel()
        XCTAssertNil(reply.error)
        XCTAssertEqual(reply.snapshot?.episodeID, episode)
    }

    @MainActor
    func testDurableMergeDefersActivePlaybackAndSurvivesReopenWithoutAccount() async throws {
        let storeURL = try makeTemporaryDirectory().appendingPathComponent("library.store")
        let library = try await LibraryStore.open(storeURL: storeURL)
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/companion.xml")!,
            effectiveURL: URL(string: "https://example.com/companion.xml")!,
            title: "Companion", episodes: [Episode(
                guid: "episode", title: "Listening", enclosureURL: URL(string: "https://example.com/audio.mp3")!
            )]
        )
        let outcome = try await library.follow(podcast)
        let feedID = outcome.feedID
        let episodeID = EpisodeID(feedID: feedID, guid: "episode")
        let start = Date(timeIntervalSinceNow: -100)
        let first = CompanionListeningUpdate(episodeID: episodeID, state: state(
            firstPass, started: start, updated: start.addingTimeInterval(10), position: 180, furthest: 180
        ))
        let deferred = try await library.applyCompanionListening(first) { episodeID }
        XCTAssertFalse(deferred)
        XCTAssertEqual(library.episode(id: episodeID)?.progress, 0)
        let imported = try await library.applyCompanionListening(first) { nil }
        XCTAssertTrue(imported)
        let seek = CompanionListeningUpdate(episodeID: episodeID, state: state(
            firstPass, started: start, updated: start.addingTimeInterval(20), position: 25, furthest: 180
        ))
        let sought = try await library.applyCompanionListening(seek) { nil }
        let duplicate = try await library.applyCompanionListening(first) { nil }
        XCTAssertTrue(sought)
        XCTAssertTrue(duplicate)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: episodeID)?.progress, 25)
        XCTAssertEqual(reopened.episode(id: episodeID)?.listening.furthestPosition, 180)
        let account = try await reopened.syncAccount()
        XCTAssertNil(account)
    }
    private func catalogPodcast(episodes: Int, episodeTitle: String = "Episode") -> Podcast {
        let url = URL(string: "https://example.com/catalog.xml")!
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        return Podcast(requestedURL: url, effectiveURL: url, title: "Catalog", episodes: (0..<episodes).map {
            Episode(guid: "e\($0)", title: "\(episodeTitle) \($0)", enclosureURL: URL(string: "https://example.com/e\($0).mp3")!,
                    publicationDate: day.addingTimeInterval(-Double($0) * 86_400), duration: 600)
        })
    }

    /// The digest is how the watch knows it already holds the iPhone's catalog, so playback progress and the cut
    /// time must never change it, and any change to what the watch stores must.
    func testCatalogDigestIgnoresListeningAndCreationTimeButNotContent() throws {
        func catalog(_ podcast: Podcast, progress: TimeInterval, createdAt: Date) -> CompanionCatalog {
            let listening = ["e0": ListeningState(passID: firstPass, position: progress, furthestPosition: progress,
                                                  updatedAt: createdAt)]
            return CompanionCatalog(
                feeds: [.init(feedID: FeedID(rawValue: "feed"), podcast: podcast, listening: listening)],
                complete: true, createdAt: createdAt
            )
        }
        let cutAt = Date(timeIntervalSince1970: 1_800_000_000)
        let base = try XCTUnwrap(catalog(catalogPodcast(episodes: 3), progress: 0, createdAt: cutAt).contentDigest)
        XCTAssertEqual(base.count, 64)

        let later = catalog(catalogPodcast(episodes: 3), progress: 240, createdAt: cutAt.addingTimeInterval(3_600))
        XCTAssertEqual(later.contentDigest, base)

        let retitled = catalog(catalogPodcast(episodes: 3, episodeTitle: "Renamed"), progress: 0, createdAt: cutAt)
        XCTAssertNotNil(retitled.contentDigest)
        XCTAssertNotEqual(retitled.contentDigest, base)
        let grown = catalog(catalogPodcast(episodes: 4), progress: 0, createdAt: cutAt)
        XCTAssertNotNil(grown.contentDigest)
        XCTAssertNotEqual(grown.contentDigest, base)
        XCTAssertNotEqual(grown.contentDigest, retitled.contentDigest)
    }

    /// A watch or an iPhone build that predates the digest sends none, and decodes the ones that carry it.
    func testCatalogDigestIsAnOptionalWireField() throws {
        let feeds = [CompanionCatalog.Feed(feedID: FeedID(rawValue: "feed"), podcast: catalogPodcast(episodes: 1), listening: [:])]
        let without = CompanionCatalog(feeds: feeds, complete: true)
        XCTAssertNil(try JSONDecoder().decode(CompanionCatalog.self, from: JSONEncoder().encode(without)).digest)
        let with = CompanionCatalog(feeds: feeds, complete: true, digest: without.contentDigest)
        XCTAssertEqual(try JSONDecoder().decode(CompanionCatalog.self, from: JSONEncoder().encode(with)).digest,
                       without.contentDigest)

        let page = CompanionCatalogPage(generation: UUID(), index: 0, count: 1, createdAt: Date(), feeds: feeds)
        XCTAssertNil(try JSONDecoder().decode(CompanionCatalogPage.self, from: JSONEncoder().encode(page)).digest)
    }

    /// Which feeds the iPhone's groups keep on the watch travels with the catalog and its pages, in the digest (so
    /// toggling a group reaches the watch), and is optional on the wire (an iPhone from before groups sends none).
    func testCatalogCarriesKeptFeedsInItsDigestAndDecodesOldPayloads() throws {
        let feeds = [CompanionCatalog.Feed(feedID: FeedID(rawValue: "feed"), podcast: catalogPodcast(episodes: 2), listening: [:])]
        let none = CompanionCatalog(feeds: feeds, complete: true)
        let kept = CompanionCatalog(
            feeds: feeds, complete: true, createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            keptFeedIDs: [FeedID(rawValue: "feed"), FeedID(rawValue: "b"), FeedID(rawValue: "b")]
        )
        XCTAssertEqual(kept.keptFeedIDs.map(\.rawValue), ["b", "feed"])

        let decoded = try JSONDecoder().decode(CompanionCatalog.self, from: JSONEncoder().encode(kept))
        XCTAssertEqual(decoded.keptFeedIDs, kept.keptFeedIDs)
        XCTAssertEqual(decoded, kept)

        // A catalog that keeps nothing hashes its podcasts alone, as builds before groups did.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .secondsSince1970
        let legacy = SHA256.hash(data: try encoder.encode(none.contentKey)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(none.contentDigest, legacy)
        XCTAssertNotEqual(kept.contentDigest, none.contentDigest)
        let reordered = CompanionCatalog(
            feeds: feeds, complete: true, keptFeedIDs: [FeedID(rawValue: "b"), FeedID(rawValue: "feed")]
        )
        XCTAssertEqual(reordered.contentDigest, kept.contentDigest)
        let fewer = CompanionCatalog(feeds: feeds, complete: true, keptFeedIDs: [FeedID(rawValue: "b")])
        XCTAssertNotEqual(fewer.contentDigest, kept.contentDigest)

        // An iPhone from before groups sends neither the catalog's nor the page's list.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(kept)) as? [String: Any])
        object.removeValue(forKey: "keptFeedIDs")
        let old = try JSONDecoder().decode(CompanionCatalog.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(old.keptFeedIDs.isEmpty)
        XCTAssertEqual(old.feeds, feeds)

        let page = CompanionCatalogPage(
            generation: UUID(), index: 0, count: 1, createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            keptFeedIDs: kept.keptFeedIDs, feeds: feeds
        )
        let roundTripped = try JSONDecoder().decode(CompanionCatalogPage.self, from: JSONEncoder().encode(page))
        XCTAssertEqual(roundTripped, page)
        var pageObject = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(page)) as? [String: Any])
        pageObject.removeValue(forKey: "keptFeedIDs")
        let oldPage = try JSONDecoder().decode(
            CompanionCatalogPage.self, from: JSONSerialization.data(withJSONObject: pageObject)
        )
        XCTAssertTrue(oldPage.keptFeedIDs.isEmpty)
    }

    /// The watch asks with the digest it imported: the iPhone answers "unchanged" without pages while its catalog
    /// still has that digest, and serves page 0 of the new catalog once the library changed. A watch build that
    /// predates the digest asks without one and always gets pages.
    @MainActor
    func testCatalogPullAskedWithTheImportedDigestCostsNothingUntilTheLibraryChanges() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        _ = try await library.follow(catalogPodcast(episodes: 3))
        let controller = PlaybackController(library: library, engine: ManualPlaybackEngine())
        let phone = PhoneCompanion(library: library, player: PlayerProxy(controller: controller, artworkStore: ArtworkStore()),
                                   controller: controller)

        let first = await phone.execute(.catalogPage(generation: nil, index: 0))
        let page = try XCTUnwrap(first.catalogPage)
        let digest = try XCTUnwrap(page.digest)
        XCTAssertFalse(page.feeds.isEmpty)

        let unchanged = await phone.execute(.catalogPage(generation: nil, index: 0, known: digest))
        XCTAssertEqual(unchanged.catalogUnchanged, true)
        XCTAssertNil(unchanged.catalogPage)

        _ = try await library.follow(Podcast(
            requestedURL: URL(string: "https://example.com/second.xml")!,
            effectiveURL: URL(string: "https://example.com/second.xml")!, title: "Second",
            episodes: [Episode(guid: "s0", title: "S0", enclosureURL: URL(string: "https://example.com/s0.mp3")!)]
        ))
        let changed = await phone.execute(.catalogPage(generation: nil, index: 0, known: digest))
        XCTAssertNil(changed.catalogUnchanged)
        XCTAssertNotEqual(try XCTUnwrap(changed.catalogPage?.digest), digest)

        let legacy = Data(#"{"catalogPage":{"index":0}}"#.utf8)
        guard case .catalogPage(nil, 0, nil) = try JSONDecoder().decode(CompanionCommand.self, from: legacy) else {
            return XCTFail("A command without a digest must still decode")
        }
    }

    /// Two libraries, as on the two devices: the watch's played state applies on the iPhone only because the
    /// catalog gave the watch the iPhone's feed ID.
    @MainActor
    func testWatchPlayedStateAppliesOnThePhoneThroughTheCatalog() async throws {
        let phone = try await LibraryStore.open(inMemory: true)
        let feedID = try await phone.follow(catalogPodcast(episodes: 25)).feedID
        let watch = try await LibraryStore.open(inMemory: true)
        try await watch.importCompanionCatalog(try await phone.companionCatalog(perFeed: 10), activeEpisodeID: nil)
        XCTAssertEqual(watch.allEpisodes.count, 10)

        let episodeID = EpisodeID(feedID: feedID, guid: "e3")
        try await watch.setPlayed(episodeID, isPlayed: true)
        let state = try XCTUnwrap(watch.episode(id: episodeID)?.listening)
        let applied = try await phone.applyCompanionListening(.init(episodeID: episodeID, state: state)) { nil }
        XCTAssertTrue(applied)
        XCTAssertEqual(phone.episode(id: episodeID)?.isPlayed, true)

        let oldest = try XCTUnwrap(watch.allEpisodes.compactMap(\.publicationDate).min())
        let page = try await phone.companionPage(feedID: feedID, before: oldest, limit: 20)
        XCTAssertEqual(page.episodeIDs.count, 15)
        try await watch.importCompanionCatalog(page, activeEpisodeID: nil)
        XCTAssertEqual(watch.allEpisodes.count, 25)
        XCTAssertEqual(watch.podcasts.map(\.feedID), [feedID])
    }

    @MainActor
    func testCatalogContentIgnoresPlaybackProgressAndACompleteCatalogUnfollowsWhatThePhoneDropped() async throws {
        let phone = try await LibraryStore.open(inMemory: true)
        let feedID = try await phone.follow(catalogPodcast(episodes: 3)).feedID
        let before = try await phone.companionCatalog(perFeed: 10)
        let episodeID = EpisodeID(feedID: feedID, guid: "e0")
        _ = try await phone.applyCompanionListening(.init(episodeID: episodeID, state: ListeningState(
            passID: firstPass, position: 40, furthestPosition: 40, updatedAt: Date()
        ))) { nil }
        let after = try await phone.companionCatalog(perFeed: 10)
        XCTAssertNotEqual(after.feeds, before.feeds)
        XCTAssertEqual(after.contentKey, before.contentKey)

        let watch = try await LibraryStore.open(inMemory: true)
        try await watch.importCompanionCatalog(after, activeEpisodeID: nil)
        XCTAssertEqual(watch.episode(id: episodeID)?.progress, 40)
        try await watch.importCompanionCatalog(CompanionCatalog(feeds: [], complete: true), activeEpisodeID: nil)
        XCTAssertTrue(watch.podcasts.isEmpty)
    }

    /// An update for a podcast the library doesn't follow can never apply. Only the iPhone waits for an episode
    /// it doesn't have yet.
    @MainActor
    func testInboxDropsUpdatesThatCanNeverApply() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let feedID = try await library.follow(catalogPodcast(episodes: 1)).feedID
        let state = ListeningState(passID: firstPass, position: 5, furthestPosition: 5, updatedAt: Date())
        let unknownFeed = CompanionListeningUpdate(episodeID: EpisodeID(feedID: FeedID(rawValue: "gone"), guid: "e0"),
                                                   state: state)
        let missingEpisode = CompanionListeningUpdate(episodeID: EpisodeID(feedID: feedID, guid: "later"), state: state)
        for keepsMissing in [true, false] {
            let key = "CompanionListeningTests.\(UUID().uuidString)"
            defer { UserDefaults.standard.removeObject(forKey: key) }
            let inbox = CompanionListeningInbox(library: library, defaultsKey: key, restoring: false,
                                                keepsMissingEpisodes: keepsMissing) { nil }
            inbox.enqueue([unknownFeed, missingEpisode])
            await inbox.apply()
            let pending = UserDefaults.standard.data(forKey: key)
                .flatMap { try? JSONDecoder().decode([CompanionListeningUpdate].self, from: $0) } ?? []
            XCTAssertEqual(pending, keepsMissing ? [missingEpisode] : [])
        }
    }

    /// Watch build 2 aborted storing a backlog of thousands of queued transfers in user defaults. A backlog keeps
    /// only each episode's newest update, before anything applies.
    @MainActor
    func testInboxKeepsOnlyTheNewestUpdatePerEpisode() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let feedID = try await library.follow(catalogPodcast(episodes: 2)).feedID
        let start = Date()
        func update(_ guid: String, _ second: Double) -> CompanionListeningUpdate {
            .init(episodeID: EpisodeID(feedID: feedID, guid: guid), state: ListeningState(
                passID: firstPass, position: second, furthestPosition: second,
                updatedAt: start.addingTimeInterval(second)
            ))
        }
        let key = "CompanionListeningTests.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let inbox = CompanionListeningInbox(library: library, defaultsKey: key, restoring: false,
                                            keepsMissingEpisodes: false) { nil }
        inbox.enqueue((1...3_000).map { update("e\($0 % 2)", Double($0)) })
        inbox.enqueue([update("e0", 10)])
        let pending = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([CompanionListeningUpdate].self, from: $0) } ?? []
        XCTAssertEqual(pending, [update("e1", 2_999), update("e0", 3_000)])
    }

    @MainActor
    func testPhoneCommandAcknowledgesActualSelectionAndRejectsMissingEpisode() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/remote.xml")!
        let podcast = Podcast(
            requestedURL: url, effectiveURL: url, title: "Remote Podcast",
            episodes: [
                Episode(guid: "selected", title: "Selected Episode",
                        enclosureURL: URL(string: "https://example.com/selected.mp3")!, duration: 120),
                Episode(guid: "other", title: "Other Episode",
                        enclosureURL: URL(string: "https://example.com/other.mp3")!, duration: 120)
            ])
        let outcome = try await library.follow(podcast)
        let feedID = outcome.feedID
        let selected = EpisodeID(feedID: feedID, guid: "selected")
        let other = EpisodeID(feedID: feedID, guid: "other")
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: library, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let phone = PhoneCompanion(library: library, player: proxy, controller: controller)

        let missing = await phone.execute(.select(EpisodeID(feedID: feedID, guid: "absent")))
        XCTAssertNotNil(missing.error)
        XCTAssertNil(missing.snapshot?.episodeID)
        let accepted = await phone.execute(.select(selected))
        XCTAssertNil(accepted.error)
        XCTAssertEqual(accepted.snapshot?.episodeID, selected)
        XCTAssertEqual(accepted.snapshot?.title, "Selected Episode")
        engine.emitTransport(isPlaying: true)
        let preserved = await phone.execute(.takeOverIfIdle(other, 42))
        XCTAssertNil(preserved.error)
        XCTAssertEqual(preserved.snapshot?.episodeID, selected)
        XCTAssertTrue(try XCTUnwrap(preserved.snapshot).isPlaying)
        let paused = await phone.execute(.togglePlayPause)
        XCTAssertNil(paused.error)
        XCTAssertEqual(paused.snapshot?.episodeID, selected)
        XCTAssertEqual(paused.snapshot?.state, .paused)
        XCTAssertFalse(try XCTUnwrap(paused.snapshot).isPlaying)
        let resumed = await phone.execute(.togglePlayPause)
        XCTAssertNil(resumed.error)
        XCTAssertTrue([.loading, .playing].contains(try XCTUnwrap(resumed.snapshot?.state)))
        XCTAssertTrue(try XCTUnwrap(resumed.snapshot).isPlaying)
        _ = await phone.execute(.togglePlayPause)
        // A takeover is answered once the iPhone's clock moves, not when its player merely starts. Like the
        // real engine's periodic observer, time keeps arriving until it does.
        let takeover = Task { await phone.execute(.takeOverIfIdle(other, 42)) }
        while engine.currentIdentity?.episodeID != other { await Task.yield() }
        let clock = Task {
            var position: TimeInterval = 42
            while !Task.isCancelled {
                position += 0.5
                engine.emitTime(position)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let takenOver = await takeover.value
        clock.cancel()
        XCTAssertNil(takenOver.error)
        XCTAssertEqual(takenOver.snapshot?.episodeID, other)
        XCTAssertEqual(takenOver.snapshot?.state, .playing)
    }

    /// An iPhone that starts the episode but never plays it (a locked iPhone that can't start audio, a stalled
    /// stream) refuses the takeover and stops, so the Watch resumes alone.
    @MainActor
    func testPhoneRefusesTakeoverWhoseClockNeverMoves() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/takeover.xml")!
        let outcome = try await library.follow(Podcast(
            requestedURL: url, effectiveURL: url, title: "Takeover",
            episodes: [Episode(guid: "episode", title: "Episode",
                               enclosureURL: URL(string: "https://example.com/episode.mp3")!, duration: 120)]
        ))
        let episode = EpisodeID(feedID: outcome.feedID, guid: "episode")
        let controller = PlaybackController(library: library, engine: ManualPlaybackEngine())
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let phone = PhoneCompanion(library: library, player: proxy, controller: controller)

        let reply = await phone.execute(.takeOverIfIdle(episode, 42))
        XCTAssertNotNil(reply.error)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertFalse(try XCTUnwrap(reply.snapshot).isPlaying)
    }

    func testSnapshotFromBuildWithoutRateStillDecodes() throws {
        let legacy = Data(#"{"position":12,"isPlaying":false,"queue":[]}"#.utf8)
        let snapshot = try JSONDecoder().decode(CompanionRemoteSnapshot.self, from: legacy)
        XCTAssertNil(snapshot.rate)
        XCTAssertEqual(snapshot.position, 12)
    }

    @MainActor
    func testPhoneRateCommandAppliesSupportedSpeedsOnly() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/rate.xml")!
        let outcome = try await library.follow(Podcast(
            requestedURL: url, effectiveURL: url, title: "Rate",
            episodes: [Episode(guid: "episode", title: "Episode",
                               enclosureURL: URL(string: "https://example.com/episode.mp3")!, duration: 120)]
        ))
        let feedID = outcome.feedID
        let controller = PlaybackController(library: library, engine: ManualPlaybackEngine())
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let phone = PhoneCompanion(library: library, player: proxy, controller: controller)
        _ = await phone.execute(.select(EpisodeID(feedID: feedID, guid: "episode")))

        let rejected = await phone.execute(.setRate(3.5))
        XCTAssertNotNil(rejected.error)
        XCTAssertEqual(rejected.snapshot?.rate, 1)
        let accepted = await phone.execute(.setRate(1.5))
        XCTAssertNil(accepted.error)
        XCTAssertEqual(accepted.snapshot?.rate, 1.5)
    }

    @MainActor
    func testPausedPhoneAdoptsCompanionBackwardSeekBeforeResuming() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/paused-companion.xml")!
        let outcome = try await library.follow(Podcast(
            requestedURL: url, effectiveURL: url, title: "Companion",
            episodes: [Episode(guid: "episode", title: "Episode",
                               enclosureURL: URL(string: "https://example.com/episode.mp3")!, duration: 120)]
        ))
        let feedID = outcome.feedID
        let id = EpisodeID(feedID: feedID, guid: "episode")
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: library, engine: engine)
        controller.playEpisode(id)
        try await controller.flushPersistence()
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitTime(75, identity: identity)
        controller.pausePlayback()
        try await controller.flushPersistence()
        let old = try XCTUnwrap(library.episode(id: id)).listening
        let incoming = ListeningState(
            passID: old.passID, passStartedAt: old.passStartedAt,
            position: 20, furthestPosition: 75,
            updatedAt: (old.updatedAt ?? Date()).addingTimeInterval(1)
        )
        let applied = try await library.applyCompanionListening(
            CompanionListeningUpdate(episodeID: id, state: incoming)
        ) { controller.activeEpisodeID }
        XCTAssertTrue(applied)
        XCTAssertEqual(controller.projection.clock.position, 20)
        XCTAssertEqual(controller.projection.playback.state, .paused)
        controller.resumePlayback()
        XCTAssertEqual(controller.projection.clock.position, 20)
        engine.emitTime(21, identity: identity)
        controller.pausePlayback()
        try await controller.flushPersistence()
        XCTAssertEqual(library.episode(id: id)?.progress, 21)
        XCTAssertEqual(library.episode(id: id)?.listening.furthestPosition, 75)
    }

    private func pageFeed(_ index: Int, episodes: Int, descriptionLength: Int) -> CompanionCatalog.Feed {
        let url = URL(string: "https://example.com/feed\(index).xml")!
        let podcast = Podcast(
            requestedURL: url, effectiveURL: url, title: "Feed \(index)",
            description: String(repeating: "p", count: 200),
            episodes: (0..<episodes).map {
                Episode(guid: "f\(index)e\($0)", title: "Episode \($0)",
                        description: String(repeating: "d", count: descriptionLength),
                        enclosureURL: URL(string: "https://example.com/\(index)/\($0).mp3")!)
            }
        )
        return CompanionCatalog.Feed(feedID: FeedID(rawValue: "feed-\(index)"), podcast: podcast, listening: [:])
    }

    private func encodedSize(_ feeds: [CompanionCatalog.Feed]) throws -> Int {
        try JSONEncoder().encode(feeds).count
    }

    func testCatalogPagesKeepOrderAndFitTheBudget() throws {
        let feeds = (0..<12).map { pageFeed($0, episodes: 10, descriptionLength: 800) }
        let pages = CompanionCatalog.pages(feeds)
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertEqual(pages.flatMap { $0 }, feeds)
        for page in pages {
            XCTAssertFalse(page.isEmpty)
            XCTAssertLessThanOrEqual(try encodedSize(page), CompanionCatalog.messageBudget)
        }
    }

    func testCatalogPageWithOneOversizedFeedGoesAloneWithoutDescriptions() throws {
        let small = pageFeed(0, episodes: 3, descriptionLength: 100)
        let huge = pageFeed(1, episodes: 40, descriptionLength: 3_000)
        let other = pageFeed(2, episodes: 3, descriptionLength: 100)
        XCTAssertGreaterThan(try encodedSize([huge]), CompanionCatalog.messageBudget)

        let pages = CompanionCatalog.pages([small, huge, other])
        XCTAssertEqual(pages.map { $0.map(\.feedID) }, [[small.feedID], [huge.feedID], [other.feedID]])
        XCTAssertEqual(pages[0], [small])
        XCTAssertEqual(pages[2], [other])
        let alone = try XCTUnwrap(pages[1].first)
        XCTAssertEqual(alone.podcast.episodes.map(\.guid), huge.podcast.episodes.map(\.guid))
        XCTAssertTrue(alone.podcast.episodes.allSatisfy { $0.description == nil })
        XCTAssertEqual(alone.podcast.description, huge.podcast.description)
        XCTAssertLessThanOrEqual(try encodedSize(pages[1]), CompanionCatalog.messageBudget)

        let smaller = CompanionCatalog.pages([huge], budget: 3_000)
        XCTAssertNil(try XCTUnwrap(smaller.first?.first).podcast.description)
    }

    func testCatalogPagesOfNoFeedsIsOneEmptyPage() {
        XCTAssertEqual(CompanionCatalog.pages([]), [[]])
    }

    @MainActor
    func testCatalogFeedsCarryPlainTextDescriptionsWithoutChaptersOrTranscripts() async throws {
        let url = URL(string: "https://example.com/rich.xml")!
        let showNotes = "<p>Intro &amp; more</p><br/>" + String(repeating: "<b>word</b> ", count: 800)
        let rich = Podcast(
            requestedURL: url, effectiveURL: url, title: "Rich", description: "<div>About &quot;us&quot;</div>" + showNotes,
            episodes: [Episode(
                guid: "rich", title: "Rich", description: showNotes,
                enclosureURL: URL(string: "https://example.com/rich.mp3")!,
                publicationDate: Date(timeIntervalSince1970: 1_700_000_000),
                chapters: [Chapter(title: "One", startTime: 0)],
                transcripts: [TranscriptLink(url: URL(string: "https://example.com/rich.vtt")!, mimeType: "text/vtt")]
            )]
        )
        let phone = try await LibraryStore.open(inMemory: true)
        _ = try await phone.follow(rich)

        let catalog = try await phone.companionCatalog(perFeed: 10)
        let feed = try XCTUnwrap(catalog.feeds.first)
        let episode = try XCTUnwrap(feed.podcast.episodes.first)
        let description = try XCTUnwrap(episode.description)
        XCTAssertTrue(description.hasPrefix("Intro & more\n"))
        XCTAssertFalse(description.contains("<"))
        XCTAssertFalse(description.contains("&amp;"))
        XCTAssertLessThanOrEqual(description.count, 1_500)
        XCTAssertTrue(episode.chapters.isEmpty)
        XCTAssertTrue(episode.transcripts.isEmpty)
        let podcastDescription = try XCTUnwrap(feed.podcast.description)
        XCTAssertTrue(podcastDescription.hasPrefix("About \"us\""))
        XCTAssertFalse(podcastDescription.contains("<"))
        XCTAssertLessThanOrEqual(podcastDescription.count, 1_500)
    }

    @MainActor
    func testLoadMorePageWithLongDescriptionsFitsTheMessageBudget() async throws {
        let url = URL(string: "https://example.com/long.xml")!
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let notes = "<p>" + String(repeating: "A long paragraph of show notes. ", count: 200) + "</p>"
        let podcast = Podcast(
            requestedURL: url, effectiveURL: url, title: "Long", description: notes,
            episodes: (0..<60).map {
                Episode(guid: "e\($0)", title: "Episode \($0)", description: notes,
                        enclosureURL: URL(string: "https://example.com/long\($0).mp3")!,
                        publicationDate: day.addingTimeInterval(-Double($0) * 86_400), duration: 600)
            }
        )
        let phone = try await LibraryStore.open(inMemory: true)
        let feedID = try await phone.follow(podcast).feedID

        let page = try await phone.companionPage(feedID: feedID, before: day.addingTimeInterval(-9 * 86_400), limit: 20)
        XCTAssertEqual(page.episodeIDs.count, 20)
        let fitted = CompanionCatalog.pages(page.feeds)
        XCTAssertEqual(fitted.count, 1)
        let reply = CompanionCatalog(feeds: fitted[0], complete: false)
        XCTAssertEqual(reply.episodeIDs, page.episodeIDs)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(reply.feeds).count, CompanionCatalog.messageBudget)
    }


}
