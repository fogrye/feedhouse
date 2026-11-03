import FeedHouseCore
import Foundation
import SwiftData

/// Display-only queries at the library's last committed state. They run beside `LibraryDatabase`, not in
/// its transaction queue, so show notes never wait for a feed refresh or a sync.
///
/// Only reads a screen shows and never acts on belong here: whatever a screen can show was published after
/// its commit, so it is already visible to this reader. Reads that decide a write stay in the queue.
actor LibraryReader {
    private typealias StoredEpisodeRecord = SchemaV11.StoredEpisodeRecord
    private let container: ModelContainer

    init(container: ModelContainer) {
        self.container = container
    }

    func episodeNotes(_ id: EpisodeID) throws -> String? {
        let key = LibraryDatabase.episodeIDString(id)
        var descriptor = FetchDescriptor<StoredEpisodeRecord>(predicate: #Predicate { $0.stableID == key })
        descriptor.fetchLimit = 1
        return try freshContext().fetch(descriptor).first?.episodeDescription
    }

    func episodeIDs(in feedID: FeedID, notesContaining text: String) throws -> Set<EpisodeID> {
        let key = feedID.rawValue
        let descriptor = FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.feedID == key && $0.episodeDescription != nil }
        )
        return Set(try freshContext().fetch(descriptor).compactMap { record in
            record.episodeDescription?.localizedCaseInsensitiveContains(text) == true
                ? EpisodeID(feedID: feedID, guid: record.guid) : nil
        })
    }

    /// A context per query: one kept between queries would hand back the rows it fetched before, with the
    /// values they had then, after the writer saved newer ones.
    private func freshContext() -> ModelContext {
        ModelContext(container)
    }
}
