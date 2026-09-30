import AVFoundation
import Foundation
import PodKnotCore
import Speech
@preconcurrency import WhisperKit

/// Transcribes a downloaded episode without a server or account. Apple's speech model is used when it supports the
/// feed's language; every other language, and any Apple failure, goes to Whisper, whose model is fetched once from
/// the public Hugging Face repository and kept on the device.
struct OnDeviceTranscriber: Sendable {
    enum Phase: Equatable, Sendable {
        case preparingModel(fraction: Double?)
        case transcribing(fraction: Double?)
    }

    typealias ProgressHandler = @Sendable (Phase) -> Void
    typealias NoteHandler = @Sendable (String) -> Void

    let modelsDirectory: URL

    init(modelsDirectory: URL) {
        self.modelsDirectory = modelsDirectory
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        DownloadFilesystem.excludeFromBackup(modelsDirectory)
    }

    func transcribe(
        audioURL downloadURL: URL,
        language: String?,
        duration: TimeInterval?,
        progress: @escaping ProgressHandler,
        note: @escaping NoteHandler = { _ in }
    ) async throws -> TranscriptDocument {
        let readable = try ReadableAudioFile(downloadURL)
        defer { readable.remove() }
        let audioURL = readable.url
        if readable.url != downloadURL {
            note("Audio opened as .\(audioURL.pathExtension), not .\(downloadURL.pathExtension)")
        }
        if let locale = await Self.appleLocale(for: language) {
            note("Apple Speech for \(locale.identifier(.bcp47)) (feed language \(language ?? "none"))")
            do {
                return try await AppleSpeechEngine(locale: locale)
                    .transcribe(audioURL: audioURL, duration: duration, progress: progress)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Whisper covers the same language, so a failure here only costs the Whisper model download.
                note("Apple Speech failed, falling back to Whisper: \(error)")
            }
        }
        try Task.checkCancellation()
        let variant = WhisperEngine.modelVariant()
        note("Whisper \(variant) (feed language \(language ?? "none"))")
        return try await WhisperEngine(modelsDirectory: modelsDirectory)
            .transcribe(audioURL: audioURL, language: language, duration: duration, progress: progress)
    }

    private static func appleLocale(for language: String?) async -> Locale? {
        guard let language, SpeechTranscriber.isAvailable else { return nil }
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language))
    }
}

private struct AppleSpeechEngine {
    let locale: Locale

    func transcribe(
        audioURL: URL,
        duration: TimeInterval?,
        progress: @escaping OnDeviceTranscriber.ProgressHandler
    ) async throws -> TranscriptDocument {
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            progress(.preparingModel(fraction: nil))
            let observation = request.progress.observe(\.fractionCompleted) { value, _ in
                progress(.preparingModel(fraction: value.fractionCompleted))
            }
            defer { observation.invalidate() }
            try await request.downloadAndInstall()
        }
        progress(.transcribing(fraction: 0))

        let audioFile = try AVAudioFile(forReading: audioURL)
        let fileDuration = Double(audioFile.length) / audioFile.processingFormat.sampleRate
        let total = duration.flatMap { $0 > 0 ? $0 : nil } ?? fileDuration
        let collector = Task {
            var segments = [TranscriptSegment]()
            for try await result in transcriber.results where result.isFinal {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = result.range.start.seconds
                let end = result.range.end.seconds
                segments.append(TranscriptSegment(
                    start: start.isFinite ? start : 0,
                    end: end.isFinite ? end : start,
                    text: text
                ))
                if total > 0, end.isFinite {
                    progress(.transcribing(fraction: min(1, end / total)))
                }
            }
            return segments
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do {
            try await withTaskCancellationHandler {
                if let lastSample = try await analyzer.analyzeSequence(from: audioFile) {
                    try await analyzer.finalizeAndFinish(through: lastSample)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } onCancel: {
                collector.cancel()
                Task { await analyzer.cancelAndFinishNow() }
            }
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        let segments = try await collector.value
        try Task.checkCancellation()
        guard !segments.isEmpty else { throw OnDeviceTranscriptionError.noSpeech }
        return TranscriptDocument(
            source: .onDevice(engine: "Apple Speech"),
            language: locale.identifier(.bcp47),
            segments: segments,
            createdAt: .now
        )
    }
}

private struct WhisperEngine {
    static let repository = "argmaxinc/whisperkit-coreml"

    let modelsDirectory: URL

    func transcribe(
        audioURL: URL,
        language: String?,
        duration: TimeInterval?,
        progress: @escaping OnDeviceTranscriber.ProgressHandler
    ) async throws -> TranscriptDocument {
        let variant = Self.modelVariant()
        let modelFolder = try await installedModel(variant, progress: progress)
        try Task.checkCancellation()
        progress(.preparingModel(fraction: nil))

        let whisper = try await WhisperKit(WhisperKitConfig(
            modelFolder: modelFolder.path,
            tokenizerFolder: modelsDirectory,
            verbose: false,
            logLevel: .none,
            prewarm: false,
            load: true,
            download: false
        ))
        let total = duration.flatMap { $0 > 0 ? $0 : nil }
        let furthest = FurthestTime()
        whisper.segmentDiscoveryCallback = { segments in
            guard let total, let end = segments.map(\.end).max() else { return }
            progress(.transcribing(fraction: min(1, furthest.advance(to: Double(end)) / total)))
        }
        progress(.transcribing(fraction: total == nil ? nil : 0))

        let whisperLanguage = Self.whisperLanguage(language)
        let options = DecodingOptions(
            task: .transcribe,
            language: whisperLanguage,
            detectLanguage: whisperLanguage == nil,
            skipSpecialTokens: true,
            chunkingStrategy: .vad
        )
        let results = try await whisper.transcribe(
            audioPath: audioURL.path,
            audioInputOptions: AudioInputOptions(audioLoadingMode: .incremental),
            decodeOptions: options,
            callback: { _ in Task.isCancelled ? false : nil }
        )
        try Task.checkCancellation()
        let segments = results
            .flatMap(\.segments)
            .compactMap { segment -> TranscriptSegment? in
                let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                return TranscriptSegment(start: Double(segment.start), end: Double(segment.end), text: text)
            }
            .sorted { $0.start < $1.start }
        guard !segments.isEmpty else { throw OnDeviceTranscriptionError.noSpeech }
        return TranscriptDocument(
            source: .onDevice(engine: "Whisper"),
            language: whisperLanguage ?? results.first?.language,
            segments: segments,
            createdAt: .now
        )
    }

    /// The most accurate multilingual model the device runs well; the simulator gets the smallest for testing.
    static func modelVariant() -> String {
#if targetEnvironment(simulator)
        return "openai_whisper-tiny"
#else
        let support = WhisperKit.recommendedModels()
        let preferred = ["openai_whisper-large-v3-v20240930_626MB", "openai_whisper-small", "openai_whisper-base"]
        return preferred.first(where: support.supported.contains) ?? support.default
#endif
    }

    /// Whisper names languages by their ISO 639-1 code, so `en-us` becomes `en`.
    static func whisperLanguage(_ language: String?) -> String? {
        guard let code = language?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first else {
            return nil
        }
        let normalized = String(code)
        return Constants.languageCodes.contains(normalized) ? normalized : nil
    }

    /// Downloads the model once; later runs load it from disk without touching the network.
    private func installedModel(_ variant: String, progress: @escaping OnDeviceTranscriber.ProgressHandler) async throws -> URL {
        let key = "transcription.whisperModelPath.\(variant)"
        if let relativePath = UserDefaults.standard.string(forKey: key) {
            let folder = modelsDirectory.appendingPathComponent(relativePath, isDirectory: true)
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.json").path) {
                return folder
            }
        }
        progress(.preparingModel(fraction: 0))
        let folder = try await WhisperKit.download(
            variant: variant,
            downloadBase: modelsDirectory,
            from: Self.repository,
            progressCallback: { value in progress(.preparingModel(fraction: value.fractionCompleted)) }
        )
        let base = modelsDirectory.standardizedFileURL.path + "/"
        let path = folder.standardizedFileURL.path
        if path.hasPrefix(base) {
            UserDefaults.standard.set(String(path.dropFirst(base.count)), forKey: key)
        }
        return folder
    }
}

/// Core Audio picks the decoder from the file extension, but feeds sometimes serve AAC from an `.mp3` address. When
/// the download doesn't open as named, a link with the extension that does open is used instead.
private struct ReadableAudioFile {
    let url: URL
    private let link: URL?

    init(_ downloadURL: URL) throws {
        if (try? AVAudioFile(forReading: downloadURL)) != nil {
            url = downloadURL
            link = nil
            return
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscriptionAudio", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stem = directory.appendingPathComponent(UUID().uuidString)
        for fileExtension in ["m4a", "mp3", "aac", "wav", "caf", "mp4"]
        where fileExtension != downloadURL.pathExtension.lowercased() {
            let candidate = stem.appendingPathExtension(fileExtension)
            try FileManager.default.createSymbolicLink(at: candidate, withDestinationURL: downloadURL)
            if (try? AVAudioFile(forReading: candidate)) != nil {
                url = candidate
                link = candidate
                return
            }
            try? FileManager.default.removeItem(at: candidate)
        }
        throw OnDeviceTranscriptionError.unreadableAudio
    }

    func remove() {
        if let link { try? FileManager.default.removeItem(at: link) }
    }
}

/// Segment callbacks can arrive out of order across chunks; progress only moves forward.
private final class FurthestTime: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double = 0

    func advance(to time: Double) -> Double {
        lock.withLock {
            value = max(value, time)
            return value
        }
    }
}

enum OnDeviceTranscriptionError: LocalizedError {
    case noSpeech
    case unreadableAudio

    var errorDescription: String? {
        switch self {
        case .noSpeech: "No speech was recognized in this episode."
        case .unreadableAudio: "This episode’s audio format can’t be transcribed."
        }
    }
}
