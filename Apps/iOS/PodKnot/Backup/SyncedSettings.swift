import Foundation

/// Playback settings kept in user defaults. The player's current speed belongs to the playback session
/// (stored with the library); a new episode starts at the default speed.
enum PlaybackPreferences {
    static let defaultRateKey = "playback.defaultRate"
    /// A speed the listener dialled in that replaces the nearest preset in the speed dial.
    static let customRateKey = "playback.customRate"
    static let showTotalDurationKey = "playback.showTotalDuration"
    /// Playing another episode moves the interrupted one to the front of the queue instead of dropping it.
    static let keepInterruptedEpisodeKey = "playback.keepInterruptedEpisode"

    static func defaultRate(in defaults: UserDefaults = .standard) -> Double {
        let rate = defaults.double(forKey: defaultRateKey)
        return rate.isFinite && rate > 0 ? rate : 1
    }

    static func keepsInterruptedEpisode(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: keepInterruptedEpisodeKey)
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
        PlaybackPreferences.keepInterruptedEpisodeKey,
        NotificationPreferences.enabledPodcastsKey,
    ]).union(DownloadPreferences.syncedKeys)

    static let fileName = "Settings.plist"

    /// Choices stored per podcast, as JSON arrays of podcast GUIDs.
    static let perPodcastKeys = [NotificationPreferences.enabledPodcastsKey, DownloadPreferences.excludedPodcastsKey]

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
