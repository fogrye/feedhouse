import Foundation
import Observation
import PodKnotCore

@MainActor @Observable
final class SettingsViewModel {
    var exportFile: ExportedSubscriptions?
    var exportError: String?
    private(set) var artworkCacheUsage: Int?
    private(set) var artworkCacheBusy = false
    private(set) var artworkCacheMessage: String?

    var artworkCacheUsageDescription: String {
        artworkCacheUsage.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            ?? (artworkCacheMessage != nil && !artworkCacheBusy ? "Unavailable" : "Calculating…")
    }

    var artworkCacheMessageIsError: Bool { artworkCacheMessage?.hasPrefix("Couldn't") == true }

    func exportSubscriptions(from library: LibraryStore) {
        do {
            let url = try SubscriptionOPML(podcasts: library.snapshot.podcasts).writeTemporaryFile()
            exportFile = ExportedSubscriptions(url: url)
        } catch {
            exportError = error.localizedDescription
        }
    }

    func loadArtworkCacheUsage(from artworkStore: ArtworkStore) async {
        artworkCacheBusy = true
        defer { artworkCacheBusy = false }
        do {
            artworkCacheUsage = try await artworkStore.diskUsage()
        } catch {
            artworkCacheMessage = "Couldn't read artwork cache: \(error.localizedDescription)"
        }
    }

    func clearArtworkCache(in artworkStore: ArtworkStore) async {
        guard !artworkCacheBusy else { return }
        artworkCacheBusy = true
        artworkCacheMessage = "Clearing artwork cache…"
        defer { artworkCacheBusy = false }
        do {
            try await artworkStore.clearCache()
        } catch {
            artworkCacheMessage = "Couldn't clear artwork cache: \(error.localizedDescription)"
            return
        }
        artworkCacheUsage = nil
        do {
            artworkCacheUsage = try await artworkStore.diskUsage()
            artworkCacheMessage = "Artwork cache cleared."
        } catch {
            artworkCacheMessage = "Artwork cache cleared, but storage usage couldn't be read: \(error.localizedDescription)"
        }
    }

    func gPodderServerStatus(for sync: GPodderSyncService) -> String {
        if sync.isConnecting { return "Connecting…" }
        guard sync.isConfigured else { return "Not configured" }
        if sync.isSyncingSubscriptions || sync.isSyncingPlayback { return "Syncing…" }
        if sync.errorMessage != nil { return "Configured · Sync unavailable" }
        return sync.configuration?.serverURL.host ?? "Configured"
    }

    func setRate(_ value: Double, customRate: Double, player: PlayerProxy) {
        let preset = PlaybackSpeedRates.options(custom: customRate)
            .first { $0.displayed == value }?.preset ?? value
        player.setRate(preset)
    }
}

struct ExportedSubscriptions: Identifiable {
    let url: URL
    var id: URL { url }
}
