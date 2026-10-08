import BackgroundTasks
import Foundation
import FeedHouseCore

/// Transcribes downloaded episodes while the iPhone charges, usually overnight, and makes chapters from the
/// transcripts of those whose feeds have none. It is a background processing request that requires external
/// power, so the system runs it when the device is plugged in and idle, and stops it when the device is unplugged
/// or needed. Off by default: the first run may download a speech model.
@MainActor
enum OvernightTranscription {
    static let taskIdentifier = "\(AppIdentifier.base).transcribe"
    static let enabledKey = "transcription.overnight"
    /// Episodes that failed overnight are not retried there; they can still be transcribed from their screen.
    private static let failedKey = "transcription.overnightFailed"
    /// Episodes whose chapters failed in this process. Their failures pass (a model still downloading, the system
    /// busy), so they are only skipped until the app launches again, and don't keep a request submitted meanwhile.
    private static var chapterFailures: Set<EpisodeID> = []

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    /// Registered during launch, before the runtime loads, so a background launch can deliver the task.
    static func register(runtime: @escaping @MainActor () -> Task<AppRuntime, Error>) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let processing = task as? BGProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                run(processing, runtime: runtime())
            }
        }
    }

    /// Asks for a charging window when there is work; cancels the request when there is none.
    static func schedule(_ runtime: AppRuntime) {
        let count = isEnabled ? candidates(in: runtime).count + chapterCandidates(in: runtime).count : 0
        guard count > 0 else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresExternalPower = true
        // Chapters from a cloud model need the network; transcription on the device doesn't.
        request.requiresNetworkConnectivity = runtime.transcriptService.cloud?.connection != nil
        do {
            try BGTaskScheduler.shared.submit(request)
            Diagnostics.log(.transcripts, "Overnight request submitted for \(count) episode\(count == 1 ? "" : "s")")
        } catch {
            Diagnostics.log(.transcripts, "Overnight request failed: \(error.localizedDescription)")
        }
    }

    /// Downloaded episodes without a saved transcript, newest first.
    static func candidates(in runtime: AppRuntime) -> [StoredEpisode] {
        let failed = failedKeys
        return runtime.libraryStore.downloads.keys
            .filter { !runtime.transcriptService.hasSavedTranscript($0) && !failed.contains(key($0)) }
            .compactMap { runtime.libraryStore.episode(id: $0) }
            .sorted { ($0.publicationDate ?? .distantPast) > ($1.publicationDate ?? .distantPast) }
    }

    /// Downloaded episodes with a saved transcript whose chapters weren't made yet, or that a connected cloud model
    /// would improve.
    static func chapterCandidates(in runtime: AppRuntime) -> [StoredEpisode] {
        runtime.libraryStore.downloads.keys
            .filter { !chapterFailures.contains($0) }
            .compactMap { runtime.libraryStore.episode(id: $0) }
            .filter { runtime.transcriptService.needsChapters($0) }
            .filter { runtime.transcriptService.hasSavedTranscript($0.id) }
    }

    /// Remembers an episode whose transcript is saved but whose chapters weren't made, unless the run was stopped.
    private static func noteChapterFailure(_ episodeID: EpisodeID, in runtime: AppRuntime) {
        guard !Task.isCancelled, let episode = runtime.libraryStore.episode(id: episodeID),
              runtime.transcriptService.needsChapters(episode),
              runtime.transcriptService.hasSavedTranscript(episodeID)
        else {
            return
        }
        chapterFailures.insert(episodeID)
    }

    private static var failedKeys: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: failedKey) ?? [])
    }

    private static func markFailed(_ episodeID: EpisodeID) {
        UserDefaults.standard.set(Array(failedKeys.union([key(episodeID)])).sorted(), forKey: failedKey)
    }

    private static func key(_ episodeID: EpisodeID) -> String {
        "\(episodeID.feedID.rawValue)\n\(episodeID.guid)"
    }

    private static func run(_ task: BGProcessingTask, runtime loading: Task<AppRuntime, Error>) {
        let work = Task { @MainActor in
            guard let runtime = try? await loading.value else { return false }
            let transcripts = runtime.transcriptService
            var completed = 0
            for episode in candidates(in: runtime) {
                if Task.isCancelled { break }
                if TranscriptLink.preferred(in: episode.transcripts) != nil {
                    transcripts.load(episode)
                } else if let audioURL = runtime.downloadService.localURL(for: episode.id) {
                    transcripts.transcribe(episode, audioURL: audioURL)
                } else {
                    continue
                }
                await withTaskCancellationHandler {
                    await transcripts.finish(episode.id)
                } onCancel: {
                    Task { @MainActor in transcripts.cancel(episode.id) }
                }
                noteChapterFailure(episode.id, in: runtime)
                if transcripts.hasSavedTranscript(episode.id) {
                    completed += 1
                } else if case .failed = transcripts.state(for: episode.id) {
                    markFailed(episode.id)
                }
            }
            // Transcripts saved above already have their chapters; these were transcribed before.
            for episode in chapterCandidates(in: runtime) {
                if Task.isCancelled { break }
                transcripts.makeChapters(for: episode.id)
                await withTaskCancellationHandler {
                    await transcripts.finish(episode.id)
                } onCancel: {
                    Task { @MainActor in transcripts.cancel(episode.id) }
                }
                noteChapterFailure(episode.id, in: runtime)
            }
            let remaining = candidates(in: runtime).count
            Diagnostics.log(.transcripts, "Overnight run finished \(completed), \(remaining) left")
            schedule(runtime)
            return !Task.isCancelled
        }
        task.expirationHandler = { @Sendable in
            work.cancel()
        }
        Diagnostics.log(.transcripts, "Overnight run started")
        Task { @MainActor in
            task.setTaskCompleted(success: await work.value)
        }
    }
}
