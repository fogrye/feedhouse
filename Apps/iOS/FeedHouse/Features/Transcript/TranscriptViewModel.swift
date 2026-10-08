import Foundation
import Observation
import FeedHouseCore

@MainActor
@Observable
final class TranscriptViewModel {
    @ObservationIgnored private var groupedDocument: TranscriptDocument?
    @ObservationIgnored private var groupedParagraphs: [TranscriptSegment] = []

    /// Paragraphs are grouped once per transcript rather than on every clock tick.
    func paragraphs(for document: TranscriptDocument) -> [TranscriptSegment] {
        if groupedDocument != document {
            groupedDocument = document
            groupedParagraphs = TranscriptParagraphs.group(document.segments)
        }
        return groupedParagraphs
    }

    func activeIndex(in paragraphs: [TranscriptSegment], episodeID: EpisodeID, player: PlayerProxy) -> Int? {
        guard player.prepared?.identity.episodeID == episodeID,
              player.clock.identity?.episodeID == episodeID else { return nil }
        return TranscriptParagraphs.activeIndex(in: paragraphs, at: player.clock.position)
    }

    func play(_ episodeID: EpisodeID, from paragraph: TranscriptSegment, player: PlayerProxy) {
        if player.prepared?.identity.episodeID == episodeID {
            player.seek(to: paragraph.start)
        } else {
            player.playEpisode(episodeID, startingAt: paragraph.start)
        }
    }

    func metadata(for episode: StoredEpisode, podcastTitle: String?) -> String {
        [podcastTitle,
         episode.publicationDate?.formatted(date: .abbreviated, time: .omitted),
         episode.duration.map { "\(Int(ceil($0 / 60))) min" }]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    func sourceDescription(_ document: TranscriptDocument) -> String {
        switch document.source {
        case .publisher: "Transcript from the publisher"
        case .onDevice(let engine): "Transcribed on this iPhone with \(engine)"
        }
    }
}
