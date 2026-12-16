import Foundation

/// Parses the Podcasting 2.0 JSON chapters format (`<podcast:chapters type="application/json+chapters">`).
public enum PodcastChaptersJSON {
    private struct Document: Decodable {
        let chapters: [Entry]
    }

    private struct Entry: Decodable {
        let startTime: Double?
        let title: String?
        let toc: Bool?
    }

    /// The listed chapters, sorted by start time. Entries with `toc: false`, a missing, negative or non-finite
    /// start, or an empty title are dropped; other fields (end time, image, link, location) are ignored. Nil when
    /// `data` isn't a chapters document.
    public static func parse(_ data: Data) -> [Chapter]? {
        guard let document = try? JSONDecoder().decode(Document.self, from: data) else { return nil }
        return document.chapters.compactMap { entry -> Chapter? in
            guard entry.toc != false,
                  let start = entry.startTime, start.isFinite, start >= 0,
                  let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty
            else { return nil }
            return Chapter(title: title, startTime: start)
        }
        .sorted { $0.startTime < $1.startTime }
    }
}
