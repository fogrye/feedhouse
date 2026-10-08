import Foundation
import FoundationModels
import NaturalLanguage
import FeedHouseCore

/// Makes chapters from a transcript on the device, without a server or account. Chapters start where the subject
/// changes, found by comparing Apple's contextual text embeddings of each minute (`TranscriptChapters`). Apple's
/// on-device language model titles them when it supports the language; otherwise a chapter is named by its
/// opening words. A cloud model connected in Settings makes them instead when the device can't do both, or always
/// when the listener asks for that.
struct TranscriptChapterMaker: Sendable {
    typealias NoteHandler = @Sendable (String) -> Void

    /// Characters of a chapter shown to the language model: its opening and a stretch from the middle. Counted in
    /// characters, not words, so languages written without spaces stay well inside the model's context too.
    static let openingExcerpt = 1_400
    static let middleExcerpt = 1_000

    static let cloudInstructions = """
        You divide a podcast episode into chapters using its timed transcript, where each line starts with [mm:ss]. \
        Start a chapter wherever the subject changes; no chapter is shorter than 3 minutes, and an hour usually has \
        4 to 12. Title each chapter in the language of the transcript: 2 to 6 words naming its subject, no speaker \
        names. Reply with only JSON: {"chapters":[{"start":<seconds from the start of the episode>,"title":"…"}]}
        """

    var cloud: CloudModelClient?

    /// Throws when the work can succeed later (a model still downloading, the system busy, the cloud model out of
    /// reach), so nothing is saved and it is tried again; empty chapters mean the transcript has none to give.
    func chapters(
        for document: TranscriptDocument,
        duration: TimeInterval?,
        note: @escaping NoteHandler = { _ in }
    ) async throws -> GeneratedChapters {
        let blocks = TranscriptChapters.blocks(from: document.segments)
        guard let last = blocks.last else { return GeneratedChapters(chapters: [], origin: .onDevice) }
        let total = max(duration ?? 0, last.end)
        guard total >= 2 * TranscriptChapters.minimumChapterDuration else {
            return GeneratedChapters(chapters: [], origin: .onDevice)
        }
        let language = Self.language(of: blocks, declared: document.language)
        let embedding = NLContextualEmbedding(language: language)
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        // Whatever keeps the model away (switched off, region, still downloading), opening words title the chapters.
        let titlesWithModel = model.isAvailable && model.supportsLocale(Locale(identifier: language.rawValue))

        if let cloud, let connection = cloud.connection, connection.alwaysUse || embedding == nil || !titlesWithModel {
            do {
                let reply = try await cloud.complete(instructions: Self.cloudInstructions,
                                                     input: TranscriptChapters.cloudPrompt(blocks: blocks))
                if let chapters = TranscriptChapters.parseCloudChapters(reply, duration: total) {
                    note("\(chapters.count) chapters from \(connection.model) (\(language.rawValue))")
                    return GeneratedChapters(chapters: chapters, origin: .cloud(model: connection.model))
                }
                note("The reply from \(connection.model) had no chapters to read; making them on the device")
            } catch let error as CloudModelError where !error.passes {
                // ponytail: a model that keeps replying badly is asked again on the next chance (the transcript
                // screen, the next night); remember the failure per episode if that turns out costly.
                note("\(connection.model) failed (\(error.localizedDescription)); making chapters on the device")
            }
        }

        guard let embedding else {
            note("No text embedding for \(language.rawValue); no chapters")
            return GeneratedChapters(chapters: [], origin: .unsupportedLanguage)
        }
        if !embedding.hasAvailableAssets {
            guard try await embedding.requestAssets() == .available else {
                throw TranscriptChapterError.embeddingUnavailable
            }
        }
        try embedding.load()
        defer { embedding.unload() }
        var vectors = [[Double]]()
        for block in blocks {
            try Task.checkCancellation()
            vectors.append(try Self.meanVector(of: block.text, embedding: embedding, language: language))
        }
        let boundaries = TranscriptChapters.boundaries(vectors: vectors, starts: blocks.map(\.start), duration: total)
        let origin: ChapterOrigin = titlesWithModel ? .onDevice : .openingWords
        guard !boundaries.isEmpty else { return GeneratedChapters(chapters: [], origin: origin) }

        note("Chapters at \(boundaries.count) changes of subject (\(language.rawValue), titles from "
             + (titlesWithModel ? "the on-device model)" : "opening words; model \(model.availability))"))
        let starts = [0] + boundaries
        var chapters = [Chapter]()
        for (index, first) in starts.enumerated() {
            try Task.checkCancellation()
            let end = index + 1 < starts.count ? starts[index + 1] : blocks.count
            let text = blocks[first..<end].map(\.text).joined(separator: " ")
            var title: String?
            if titlesWithModel {
                title = try await Self.modelTitle(for: text, model: model, note: note)
            }
            // The first chapter starts with the episode, not with the first words spoken.
            chapters.append(Chapter(title: title ?? Self.openingWords(of: text),
                                    startTime: index == 0 ? 0 : blocks[first].start))
        }
        return GeneratedChapters(chapters: chapters, origin: origin)
    }

    private static func language(of blocks: [TranscriptSegment], declared: String?) -> NLLanguage {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(blocks.prefix(5).map(\.text).joined(separator: " ").prefix(4_000)))
        if let recognized = recognizer.dominantLanguage { return recognized }
        let code = declared?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first
        return code.map { NLLanguage(String($0)) } ?? .english
    }

    /// The average of the block's token vectors.
    private static func meanVector(
        of text: String, embedding: NLContextualEmbedding, language: NLLanguage
    ) throws -> [Double] {
        let result = try embedding.embeddingResult(for: text, language: language)
        var sum = [Double](repeating: 0, count: embedding.dimension)
        var count = 0.0
        result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, _ in
            for index in sum.indices where index < vector.count {
                sum[index] += vector[index]
            }
            count += 1
            return true
        }
        return count > 0 ? sum.map { $0 / count } : sum
    }

    /// A title from the on-device model, or nil when it declines this content; those chapters fall back to their
    /// opening words. Errors that pass with time are thrown.
    private static func modelTitle(
        for text: String, model: SystemLanguageModel, note: NoteHandler
    ) async throws -> String? {
        let middle = text.index(text.startIndex, offsetBy: text.count / 2)
        let excerpt = String(text.prefix(openingExcerpt)) + " … " + String(text[middle...].prefix(middleExcerpt))
        let session = LanguageModelSession(
            model: model,
            instructions: "You title the chapters of a podcast episode, in the language of its transcript."
        )
        do {
            // Plain text: the permissive guardrails don't apply to guided generation.
            let reply = try await session.respond(to: """
                Chapter transcript excerpt:
                \(excerpt)

                Reply with only a title for this chapter: 2 to 6 words naming its subject, no quotes, no speaker names.
                """)
            return cleanedTitle(reply.content)
        } catch where declines(error) {
            note("Chapter title declined: \(error)")
            return nil
        }
    }

    /// Whether the model turned this content down, as opposed to being busy or not ready.
    private static func declines(_ error: any Error) -> Bool {
        if #available(iOS 27.0, macOS 27.0, *), let error = error as? LanguageModelError {
            switch error {
            case .guardrailViolation, .refusal, .contextSizeExceeded, .unsupportedLanguageOrLocale,
                 .unsupportedTranscriptContent:
                return true
            default:
                return false
            }
        }
        guard let error = error as? LanguageModelSession.GenerationError else { return false }
        switch error {
        case .guardrailViolation, .refusal, .exceededContextWindowSize, .unsupportedLanguageOrLocale, .decodingFailure:
            return true
        default:
            return false
        }
    }

    /// The model's reply as a title, or nil when it is an explanation or refusal rather than a title.
    static func cleanedTitle(_ reply: String) -> String? {
        var title = reply.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if let label = title.range(of: #"^\s*(chapter\s+)?title\s*:"#, options: [.regularExpression, .caseInsensitive]) {
            title.removeSubrange(label)
        }
        title = title.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"'“”‘’«»*#.:")))
        let lowered = title.lowercased()
        guard !title.isEmpty, title.count <= 80, title.split(separator: " ").count <= 10,
              !["sorry", "i can't", "i cannot", "i'm unable", "i am unable"].contains(where: lowered.contains)
        else {
            return nil
        }
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    /// The start of the chapter's first sentence, for languages the on-device model doesn't title. A chapter that
    /// opens mid-sentence is named by the next sentence when one starts soon after.
    static func openingWords(of text: String) -> String {
        let sentenceEnds = ".!?…。！？"
        var trimmed = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if trimmed.first?.isLowercase == true,
           let end = trimmed.prefix(300).firstIndex(where: { sentenceEnds.contains($0) }) {
            let next = trimmed[trimmed.index(after: end)...].drop { $0.isWhitespace || sentenceEnds.contains($0) }
            if !next.isEmpty { trimmed = next }
        }
        let sentence = trimmed.prefix { !sentenceEnds.contains($0) }
        let words = sentence.split(whereSeparator: \.isWhitespace)
        var opening = words.prefix(8).joined(separator: " ")
        if opening.count > 60 {
            opening = String(opening.prefix(60))
            if let space = opening.lastIndex(of: " ") { opening = String(opening[..<space]) }
        }
        if opening.count < sentence.trimmingCharacters(in: .whitespaces).count {
            opening = opening.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
        }
        return opening.prefix(1).uppercased() + opening.dropFirst()
    }
}

struct GeneratedChapters: Equatable, Sendable {
    let chapters: [Chapter]
    let origin: ChapterOrigin
}

enum TranscriptChapterError: LocalizedError {
    case embeddingUnavailable

    var errorDescription: String? {
        switch self {
        case .embeddingUnavailable: "The text model for this language isn’t available yet."
        }
    }
}
