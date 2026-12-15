import Foundation
import FeedHouseCore

/// Playback settings kept in user defaults. The player's current speed belongs to the playback session
/// (stored with the library); a new episode starts at the default speed.
enum PlaybackPreferences {
    static let defaultRateKey = "playback.defaultRate"
    /// A speed the listener dialled in that replaces the nearest preset in the speed dial.
    static let customRateKey = "playback.customRate"
    static let showTotalDurationKey = "playback.showTotalDuration"
    /// What the headphones' next and previous controls do; a `HeadphoneControls` raw value.
    static let headphoneControlsKey = "playback.headphoneControls"
    /// Each podcast's own starting speed: JSON `[podcastGUID: Double]`. A podcast without an entry starts at the
    /// default speed. Synced, since podcasts are named by `PodcastGUID`.
    static let podcastRatesKey = "playback.podcastRates"
    /// Whether the app learns a podcast's speed from the speeds the listener picks. Defaults to on.
    static let learnsPodcastRatesKey = "playback.learnsPodcastRates"
    /// The speeds recently settled on per podcast while learning: JSON `[podcastGUID: [PodcastSpeedChoice]]`.
    /// Stays on this device.
    static let podcastRateChoicesKey = "playback.podcastRateChoices"

    static func defaultRate(in defaults: UserDefaults = .standard) -> Double {
        let rate = defaults.double(forKey: defaultRateKey)
        return rate.isFinite && rate > 0 ? rate : 1
    }

    static func podcastRates(from data: Data?) -> [String: Double] {
        guard let data, let rates = try? JSONDecoder().decode([String: Double].self, from: data) else { return [:] }
        return rates.filter { $0.value.isFinite && $0.value > 0 }
    }

    static func podcastRates(in defaults: UserDefaults = .standard) -> [String: Double] {
        podcastRates(from: defaults.data(forKey: podcastRatesKey))
    }

    static func setPodcastRates(_ rates: [String: Double], in defaults: UserDefaults = .standard) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        defaults.set(try? encoder.encode(rates), forKey: podcastRatesKey)
    }

    /// The speed an episode of this podcast starts at: the podcast's own, else the default.
    static func startRate(forPodcast podcastGUID: String?, in defaults: UserDefaults = .standard) -> Double {
        podcastGUID.flatMap { podcastRates(in: defaults)[$0] } ?? defaultRate(in: defaults)
    }

    static func learnsPodcastRates(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: learnsPodcastRatesKey) as? Bool ?? true
    }

    static func headphoneControls(in defaults: UserDefaults = .standard) -> HeadphoneControls {
        defaults.string(forKey: headphoneControlsKey).flatMap(HeadphoneControls.init(rawValue:)) ?? .skip
    }

    /// Settings this build no longer has, removed from this device once.
    static let retiredKeys = [
        "playback.keepInterruptedEpisode", "playback.keepInterruptedPodcasts", "playback.replaceInterruptedPodcasts",
    ]

    static func removeRetiredKeys(in defaults: UserDefaults = .standard) {
        for key in retiredKeys where defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
    }
}

/// What a headset's or AirPods' next and previous controls (a double or triple press) do.
enum HeadphoneControls: String, CaseIterable, Identifiable {
    /// Next skips forward 30 seconds, previous skips back 15.
    case skip
    /// Next plays the next episode in Up Next; previous still skips back 15 seconds.
    case nextEpisode

    var id: Self { self }

    var label: String {
        switch self {
        case .skip: "Skip 15s / 30s"
        case .nextEpisode: "Next Episode"
        }
    }
}

/// The one list of user defaults that follow the listener, and only while iCloud Backup is on.
/// Anything not listed stays on this device: which episodes were auto-downloaded here and since when, recent
/// searches, gPodder and diagnostics state, and the iCloud Backup switch itself.
enum SyncedSettings {
    /// Every setting synced live through iCloud key-value storage and carried in the iCloud backup. Per-podcast
    /// choices name podcasts by `PodcastGUID`, which every device shares, so they sync like the rest.
    static let keys: Set<String> = Set([
        DurationDisplayStyle.storageKey,
        PlaybackPreferences.defaultRateKey,
        PlaybackPreferences.customRateKey,
        PlaybackPreferences.showTotalDurationKey,
        PlaybackPreferences.headphoneControlsKey,
        PlaybackPreferences.podcastRatesKey,
        PlaybackPreferences.learnsPodcastRatesKey,
        SectionPlaybackSettings.insertedAdsKey,
        SectionPlaybackSettings.promotionsKey,
        PodcastSectionOverride.storageKey,
        SectionPlaybackSettings.speedUpRateKey,
        NotificationPreferences.enabledPodcastsKey,
    ]).union(DownloadPreferences.syncedKeys).union(GroupPreferences.syncedKeys)

    static let fileName = "Settings.plist"

    /// Choices stored per podcast, as JSON arrays of podcast GUIDs.
    static let perPodcastKeys = [
        NotificationPreferences.enabledPodcastsKey, DownloadPreferences.excludedPodcastsKey,
    ]

    /// Moves per-podcast choices to a podcast's new GUID, such as when its feed starts declaring
    /// `<podcast:guid>` or moves to another URL. Keyed old → new.
    static func movePodcastSettings(_ changes: [String: String], in defaults: UserDefaults) {
        guard !changes.isEmpty else { return }
        for key in perPodcastKeys {
            guard let data = defaults.data(forKey: key),
                  let stored = try? JSONDecoder().decode([String].self, from: data) else { continue }
            var podcasts = Set(stored)
            var moved = false
            for (old, new) in changes where podcasts.remove(old) != nil {
                podcasts.insert(new)
                moved = true
            }
            if moved { defaults.setSortedJSON(podcasts, forKey: key) }
        }
        let rates = PlaybackPreferences.podcastRates(in: defaults)
        var movedRates = rates
        for (old, new) in changes {
            guard let rate = movedRates.removeValue(forKey: old) else { continue }
            if movedRates[new] == nil { movedRates[new] = rate }
        }
        if movedRates != rates { PlaybackPreferences.setPodcastRates(movedRates, in: defaults) }
        let sections = PodcastSectionOverride.overrides(in: defaults)
        var movedSections = sections
        for (old, new) in changes {
            guard let value = movedSections.removeValue(forKey: old) else { continue }
            if movedSections[new] == nil { movedSections[new] = value }
        }
        if movedSections != sections { PodcastSectionOverride.setOverrides(movedSections, in: defaults) }
        let included = DownloadPreferences.decodeIncludedPodcasts(
            defaults.data(forKey: DownloadPreferences.includedPodcastsKey)
        )
        var movedIncluded = included
        for (old, new) in changes {
            guard let date = movedIncluded.removeValue(forKey: old) else { continue }
            if movedIncluded[new] == nil { movedIncluded[new] = date }
        }
        if movedIncluded != included { DownloadPreferences.setIncludedPodcasts(movedIncluded, in: defaults) }
        movePodcastsInGroups(changes, in: defaults)
    }

    /// Group members and dismissed banners are stored as ordered/plain GUID lists, not the sorted sets above.
    private static func movePodcastsInGroups(_ changes: [String: String], in defaults: UserDefaults) {
        if let data = defaults.data(forKey: GroupPreferences.groupsKey) {
            var groups = GroupPreferences.decodeGroups(data)
            var moved = false
            for index in groups.indices {
                var seen = Set<String>()
                let guids = groups[index].podcastGUIDs.map { changes[$0] ?? $0 }.filter { seen.insert($0).inserted }
                if guids != groups[index].podcastGUIDs {
                    groups[index].podcastGUIDs = guids
                    moved = true
                }
            }
            if moved { defaults.set(GroupPreferences.encode(groups), forKey: GroupPreferences.groupsKey) }
        }
        if let data = defaults.data(forKey: GroupPreferences.dismissedBannersKey) {
            let stored = GroupPreferences.decodeStrings(data)
            let moved = Set(stored.map { changes[$0] ?? $0 })
            if moved != stored { defaults.set(GroupPreferences.encode(moved), forKey: GroupPreferences.dismissedBannersKey) }
        }
    }

    /// The listed values currently set on this device, as a property list.
    static func encoded(from defaults: UserDefaults) throws -> Data {
        var values: [String: Any] = [:]
        for key in keys {
            if let value = defaults.object(forKey: key) { values[key] = value }
        }
        return try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
    }

    /// Applies a backup's settings. Keys that aren't listed are ignored, whatever the file contains.
    static func apply(_ data: Data, to defaults: UserDefaults) {
        guard let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return }
        for (key, value) in values where keys.contains(key) {
            defaults.set(value, forKey: key)
        }
    }
}

extension UserDefaults {
    /// Stores a per-podcast choice as a sorted JSON array of strings (`SyncedSettings.perPodcastKeys`).
    func setSortedJSON(_ values: Set<String>, forKey key: String) {
        set(try? JSONEncoder().encode(values.sorted()), forKey: key)
    }
}
