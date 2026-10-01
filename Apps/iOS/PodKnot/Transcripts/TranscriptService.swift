import Foundation
import Observation
import PodKnotCore

/// Owns transcript loading and on-device transcription, so a transcription keeps running when its screen closes.
/// A publisher transcript is preferred; a downloaded episode without one can be transcribed on the device.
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
    @ObservationIgnored private let store: TranscriptStore
    @ObservationIgnored private let transcriber: OnDeviceTranscriber
    @ObservationIgnored private let session: URLSession

    init(
        store: TranscriptStore = TranscriptStore(directory: TranscriptStore.applicationSupport("Transcripts")),
        transcriber: OnDeviceTranscriber = OnDeviceTranscriber(
            modelsDirectory: TranscriptStore.applicationSupport("TranscriptionModels")
        ),
        session: URLSession = .shared
    ) {
        self.store = store
        self.transcriber = transcriber
        self.session = session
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
        guard documents[episodeID] == nil, tasks[episodeID] == nil else { return }
        if viewers[episodeID] == nil {
            if store.contains(episodeID) { return }
        } else if let saved = store.load(episodeID) {
            documents[episodeID] = saved
            return
        }
        guard let link = TranscriptLink.preferred(in: episode.transcripts), let format = link.format else { return }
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

    /// Transcribes the episode's downloaded audio on the device.
    func transcribe(_ episode: StoredEpisode, audioURL: URL) {
        let episodeID = episode.id
        guard tasks[episodeID] == nil else { return }
        let store = store
        let transcriber = transcriber
        run(episodeID, initialState: .preparingModel(fraction: nil)) { report in
            let document = try await transcriber.transcribe(
                audioURL: audioURL,
                language: episode.language,
                duration: episode.duration
            ) { phase in
                Task { @MainActor in report(phase) }
            } note: { message in
                Task { @MainActor in Diagnostics.log(.transcripts, message) }
            }
            try store.save(document, for: episodeID)
            return document
        }
    }

    /// Whether the episode has a transcript saved on this device, without loading it.
    func hasSavedTranscript(_ episodeID: EpisodeID) -> Bool {
        documents[episodeID] != nil || store.contains(episodeID)
    }

    /// Waits for the episode's current load or transcription, if any, to finish.
    func finish(_ episodeID: EpisodeID) async {
        await tasks[episodeID]?.value
    }

    func cancel(_ episodeID: EpisodeID) {
        tasks[episodeID]?.cancel()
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
            case .failure(let error) where error is CancellationError || Task.isCancelled:
                self.states[episodeID] = nil
            case .failure(let error):
                Diagnostics.log(.transcripts, "Transcript failed: \(error)")
                self.states[episodeID] = .failed(error.localizedDescription)
            }
        }
    }
}
