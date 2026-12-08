import Foundation
import Observation
import OSLog
import UIKit
import FeedHouseCore

/// A podcast's new starting speed, announced with an Undo.
struct PodcastSpeedNotice: Equatable, Identifiable {
    let id = UUID()
    let podcastGUID: String
    let podcastTitle: String
    let rate: Double
    /// The podcast's entry before this speed was learned; nil when it followed the default speed.
    let previousRate: Double?
}

/// Each podcast's own starting speed, learned from the speeds the listener picks in its episodes
/// (`PodcastSpeedRules`) or set by hand.
@MainActor
@Observable
final class PodcastSpeeds {
    /// How long a speed change must stay before it counts as a choice, so dial steps and corrections don't.
    static let settleDelay: Duration = .seconds(4)
    private static let sameRateEpsilon = 0.001

    /// The only observed property: a notice redraws just the toast.
    private(set) var notice: PodcastSpeedNotice?

    @ObservationIgnored private var pendingNotice: PodcastSpeedNotice?
    @ObservationIgnored private var pendingChoice: (episodeID: EpisodeID, rate: Double)?
    @ObservationIgnored private(set) var settleTask: Task<Void, Never>?
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let player: PlayerProxy
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private let isActive: @MainActor () -> Bool

    init(
        library: LibraryStore,
        player: PlayerProxy,
        defaults: UserDefaults = .standard,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        isActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        self.library = library
        self.player = player
        self.defaults = defaults
        self.sleep = sleep
        self.isActive = isActive
    }

    /// The listener changed the speed in an episode. It counts once it has stayed for `settleDelay`; a change in
    /// another episode settles the pending one first.
    func rateChosen(_ rate: Double, in episodeID: EpisodeID) {
        guard PlaybackPreferences.learnsPodcastRates(in: defaults) else { return }
        if let pending = pendingChoice, pending.episodeID != episodeID { settlePendingChoice() }
        pendingChoice = (episodeID, rate)
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do { try await sleep(Self.settleDelay) } catch { return }
            if Task.isCancelled { return }
            settlePendingChoice()
        }
    }

    /// Counts the pending choice now and learns the podcast's speed when the choices agree.
    func settlePendingChoice() {
        settleTask?.cancel()
        settleTask = nil
        guard let choice = pendingChoice else { return }
        pendingChoice = nil
        guard let podcast = library.podcast(feedID: choice.episodeID.feedID) else { return }
        let guid = podcast.podcastGUID
        var allChoices = storedChoices()
        let outcome = PodcastSpeedRules.record(
            PodcastSpeedChoice(episodeGUID: choice.episodeID.guid, rate: choice.rate),
            after: allChoices[guid] ?? [],
            startRate: PlaybackPreferences.startRate(forPodcast: guid, in: defaults)
        )
        allChoices[guid] = outcome.choices.isEmpty ? nil : outcome.choices
        storeChoices(allChoices)
        guard let learned = outcome.learnedRate else { return }
        let previous = PlaybackPreferences.podcastRates(in: defaults)[guid]
        storeRate(learned, forPodcast: guid)
        Logger.playback.notice("podcast speed learned \(learned, privacy: .public)")
        let learnedNotice = PodcastSpeedNotice(
            podcastGUID: guid, podcastTitle: podcast.title, rate: learned, previousRate: previous
        )
        if isActive() {
            notice = learnedNotice
        } else {
            pendingNotice = learnedNotice
        }
    }

    /// Sets a podcast's starting speed, or clears it with nil. When the playing episode is of this podcast and
    /// still at the old starting speed, the player follows; otherwise the current episode keeps its speed.
    func setRate(_ rate: Double?, forPodcast podcastGUID: String) {
        let oldStart = PlaybackPreferences.startRate(forPodcast: podcastGUID, in: defaults)
        storeRate(rate, forPodcast: podcastGUID)
        clearChoices(forPodcast: podcastGUID)
        if let playing = player.playback.identity?.episodeID,
           library.podcast(feedID: playing.feedID)?.podcastGUID == podcastGUID,
           abs(player.playback.rate - oldStart) < Self.sameRateEpsilon {
            player.setRate(PlaybackPreferences.startRate(forPodcast: podcastGUID, in: defaults))
        }
        // After the switch above, which reports a choice of its own.
        if let pending = pendingChoice, library.podcast(feedID: pending.episodeID.feedID)?.podcastGUID == podcastGUID {
            pendingChoice = nil
            settleTask?.cancel()
            settleTask = nil
        }
    }

    /// Restores the podcast's entry from before the speed was learned.
    func undo(_ notice: PodcastSpeedNotice) {
        storeRate(notice.previousRate, forPodcast: notice.podcastGUID, roundingToDefault: false)
        clearChoices(forPodcast: notice.podcastGUID)
        if self.notice == notice { self.notice = nil }
    }

    func dismissNotice() {
        notice = nil
    }

    /// Shows a speed learned while the app was in the background.
    func sceneBecameActive() {
        guard let pendingNotice else { return }
        self.pendingNotice = nil
        notice = pendingNotice
    }

    // MARK: - Storage

    /// A speed within 0.001 of the default removes the entry, so the podcast follows the default. Writes only on
    /// change.
    private func storeRate(_ rate: Double?, forPodcast guid: String, roundingToDefault: Bool = true) {
        var rates = PlaybackPreferences.podcastRates(in: defaults)
        let original = rates
        if let rate, !(roundingToDefault && abs(rate - PlaybackPreferences.defaultRate(in: defaults)) < Self.sameRateEpsilon) {
            rates[guid] = rate
        } else {
            rates[guid] = nil
        }
        if rates != original { PlaybackPreferences.setPodcastRates(rates, in: defaults) }
    }

    private func storedChoices() -> [String: [PodcastSpeedChoice]] {
        guard let data = defaults.data(forKey: PlaybackPreferences.podcastRateChoicesKey),
              let choices = try? JSONDecoder().decode([String: [PodcastSpeedChoice]].self, from: data)
        else { return [:] }
        return choices
    }

    private func storeChoices(_ choices: [String: [PodcastSpeedChoice]]) {
        guard choices != storedChoices() else { return }
        if choices.isEmpty {
            defaults.removeObject(forKey: PlaybackPreferences.podcastRateChoicesKey)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        defaults.set(try? encoder.encode(choices), forKey: PlaybackPreferences.podcastRateChoicesKey)
    }

    private func clearChoices(forPodcast guid: String) {
        var choices = storedChoices()
        guard choices.removeValue(forKey: guid) != nil else { return }
        storeChoices(choices)
    }
}
