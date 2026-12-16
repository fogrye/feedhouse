import Foundation
import Observation
import FeedHouseCore

/// Owns transcript loading and on-device transcription, so a transcription keeps running when its screen closes.
/// A publisher transcript is preferred; a downloaded episode without one can be transcribed on the device. An episode
/// whose feed has no chapters gets chapters made from its transcript.
@MainActor
@Observable
final class TranscriptService {
    enum State: Equatable {
        case idle
        case loadingPublisher
        case preparingModel(fraction: Double?)
        case transcribing(fraction: Double?)
        case failed(String)
    }

    /// Only the transcripts a screen is showing; the rest stay on disk.
    private(set) var documents: [EpisodeID: TranscriptDocument] = [:]
    private(set) var states: [EpisodeID: State] = [:]
    /// How many screens show each episode's transcript.
    @ObservationIgnored private var viewers: [EpisodeID: Int] = [:]
    @ObservationIgnored private var tasks: [EpisodeID: Task<Void, Never>] = [:]
    @ObservationIgnored private var chapterWork: [EpisodeID: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private let store: TranscriptStore
    @ObservationIgnored private let transcriber: OnDeviceTranscriber
    @ObservationIgnored private let session: URLSession
    /// Where made chapters are saved; without a library none are made.
    @ObservationIgnored private let library: LibraryStore?
    @ObservationIgnored private let makeChapters: ChapterMaking
    /// The cloud model connected in Settings, if any; with one, chapters the device could only half make are made
    /// again.
    @ObservationIgnored let cloud: CloudModelClient?

    typealias ChapterMaking = @Sendable (TranscriptDocument, _ duration: TimeInterval?) async throws
        -> GeneratedChapters

    init(
        store: TranscriptStore = TranscriptStore(directory: TranscriptStore.applicationSupport("Transcripts")),
        transcriber: OnDeviceTranscriber = OnDeviceTranscriber(
            modelsDirectory: TranscriptStore.applicationSupport("TranscriptionModels")
        ),
        session: URLSession = .shared,
        library: LibraryStore? = nil,
        cloud: CloudModelClient? = nil,
        makeChapters: ChapterMaking? = nil
    ) {
        self.store = store
        self.transcriber = transcriber
        self.session = session
        self.library = library
        self.cloud = cloud
        self.makeChapters = makeChapters ?? { document, duration in
            try await TranscriptChapterMaker(cloud: cloud).chapters(for: document, duration: duration) { message in
                Task { @MainActor in Diagnostics.log(.transcripts, message) }
            }
        }
    }

    /// Whether the episode's chapters should be made from its transcript now.
    func needsChapters(_ episode: StoredEpisode) -> Bool {
        episode.needsGeneratedChapters(cloudConnected: cloud?.connection != nil)
    }

    func state(for episodeID: EpisodeID) -> State {
        states[episodeID] ?? .idle
    }

    func isWorking(on episodeID: EpisodeID) -> Bool {
        tasks[episodeID] != nil
    }

    /// A screen starts showing the episode's transcript: keeps it in memory until `hide`, and loads it.
    func show(_ episode: StoredEpisode) {
        viewers[episode.id, default: 0] += 1
        load(episode)
        makeChapters(for: episode.id)
    }

    /// A screen stops showing the episode's transcript; the last one to leave drops it from memory.
    func hide(_ episodeID: EpisodeID) {
        guard let count = viewers[episodeID] else { return }
        if count > 1 {
            viewers[episodeID] = count - 1
        } else {
            viewers[episodeID] = nil
            documents[episodeID] = nil
        }
    }

    /// Shows a saved transcript, or fetches the publisher's when the episode declares a timed one. Without a
    /// screen showing it, a fetched transcript is only saved.
    func load(_ episode: StoredEpisode) {
        let episodeID = episode.id
        guard tasks[episodeID] == nil else { return }
        let link = TranscriptLink.preferred(in: episode.transcripts)
        if let shown = documents[episodeID] {
            guard Self.isReplaced(shown, by: link) else { return }
        } else if viewers[episodeID] == nil {
            if store.contains(episodeID) { return }
        } else if let saved = store.load(episodeID) {
            if !Self.isReplaced(saved, by: link) {
                documents[episodeID] = saved
                return
            }
        }
        guard let link, let format = link.format else { return }
        let store = store
        let session = session
        run(episodeID, initialState: .loadingPublisher) { _ in
            let (data, response) = try await session.data(from: link.url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            let segments = try await Task.detached { TranscriptParser.parse(data, format: format) }.value
            guard let segments else { throw URLError(.cannotParseResponse) }
            let document = TranscriptDocument(
                source: .publisher(link.url),
                language: link.language ?? episode.language,
                segments: segments,
                createdAt: .now
            )
            try store.save(document, for: episodeID)
            return document
        }
    }

    /// A publisher transcript saved from another URL than the one the episode declares now (sync regenerated it).
    /// On-device transcripts and episodes without a usable link are never replaced.
    private static func isReplaced(_ document: TranscriptDocument, by link: TranscriptLink?) -> Bool {
        guard case .publisher(let url) = document.source, let link, link.format != nil else { return false }
        return url != link.url
    }

    /// Transcribes the episode's downloaded audio on the device. For a Megaphone session the engines time cues on
    /// the file's own audio, ads included; the saved cues are on the ad-free timeline like everything else.
    func transcribe(_ episode: StoredEpisode, audioURL: URL) {
        let episodeID = episode.id
        guard tasks[episodeID] == nil else { return }
        let store = store
        let transcriber = transcriber
        let adMap = DownloadFilesystem.adMap(forFileAt: audioURL)
        run(episodeID, initialState: .preparingModel(fraction: nil)) { report in
            var document = try await transcriber.transcribe(
                audioURL: audioURL,
                language: episode.language,
                duration: adMap?.sessionDuration ?? episode.duration
            ) { phase in
                Task { @MainActor in report(phase) }
            } note: { message in
                Task { @MainActor in Diagnostics.log(.transcripts, message) }
            }
            if let adMap { document = document.onAdFreeTimeline(of: adMap) }
            try store.save(document, for: episodeID)
            return document
        }
    }

    /// Whether the episode has a transcript saved on this device, without loading it.
    func hasSavedTranscript(_ episodeID: EpisodeID) -> Bool {
        documents[episodeID] != nil || store.contains(episodeID)
    }

    /// Makes chapters from the episode's saved transcript when its feed has none and none were made yet (or a
    /// connected cloud model would improve those made); `again` remakes them from a new transcript.
    func makeChapters(for episodeID: EpisodeID, from document: TranscriptDocument? = nil, again: Bool = false) {
        guard let library, let episode = library.episode(id: episodeID), !episode.hasFeedChapters,
              again || needsChapters(episode),
              again || chapterWork[episodeID] == nil,
              document != nil || documents[episodeID] != nil || store.contains(episodeID)
        else {
            return
        }
        chapterWork[episodeID]?.task.cancel()
        let saved = document ?? documents[episodeID]
        let store = store
        let makeChapters = makeChapters
        let token = UUID()
        let task = Task { [weak self] in
            defer {
                if self?.chapterWork[episodeID]?.token == token {
                    self?.chapterWork[episodeID] = nil
                }
            }
            do {
                var loaded = saved
                if loaded == nil { loaded = await Task.detached { store.load(episodeID) }.value }
                guard let document = loaded else { return }
                let made = try await makeChapters(document, episode.duration)
                try Task.checkCancellation()
                try await library.setGeneratedChapters(made.chapters, origin: made.origin, for: episodeID)
                Diagnostics.log(.transcripts, "Saved \(made.chapters.count) chapters made from the transcript")
            } catch is CancellationError {
            } catch {
                // Nothing is saved, so the next chance (the transcript screen, an overnight run) tries again.
                Diagnostics.log(.transcripts, "Chapters failed: \(error)")
            }
        }
        chapterWork[episodeID] = (token, task)
    }

    /// Waits for the episode's current load or transcription, and the chapters made from it, to finish.
    func finish(_ episodeID: EpisodeID) async {
        await tasks[episodeID]?.value
        await chapterWork[episodeID]?.task.value
    }

    func cancel(_ episodeID: EpisodeID) {
        tasks[episodeID]?.cancel()
        chapterWork[episodeID]?.task.cancel()
    }

    /// Forgets a saved transcript, for example to transcribe again with a newer model.
    func discard(_ episodeID: EpisodeID) {
        cancel(episodeID)
        store.remove(episodeID)
        documents[episodeID] = nil
        states[episodeID] = nil
    }

    private func run(
        _ episodeID: EpisodeID,
        initialState: State,
        work: @escaping @Sendable (_ report: @escaping @MainActor @Sendable (OnDeviceTranscriber.Phase) -> Void) async throws
            -> TranscriptDocument
    ) {
        states[episodeID] = initialState
        tasks[episodeID] = Task { [weak self] in
            let report: @MainActor @Sendable (OnDeviceTranscriber.Phase) -> Void = { phase in
                guard let self, self.tasks[episodeID] != nil else { return }
                switch phase {
                case .preparingModel(let fraction): self.states[episodeID] = .preparingModel(fraction: fraction)
                case .transcribing(let fraction): self.states[episodeID] = .transcribing(fraction: fraction)
                }
            }
            let result: Result<TranscriptDocument, any Error>
            do {
                result = .success(try await work(report))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.tasks[episodeID] = nil
            switch result {
            case .success(let document):
                if self.viewers[episodeID] != nil {
                    self.documents[episodeID] = document
                }
                self.states[episodeID] = nil
                self.makeChapters(for: episodeID, from: document, again: true)
            case .failure(let error) where error is CancellationError || Task.isCancelled:
                self.states[episodeID] = nil
            case .failure(let error):
                Diagnostics.log(.transcripts, "Transcript failed: \(error)")
                self.states[episodeID] = .failed(error.localizedDescription)
            }
        }
    }
}
