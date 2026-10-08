import Foundation

/// Apple's podcast genre taxonomy, as served by the keyless genre service for genre 26 (Podcasts).
/// RSS `itunes:category` values use these names, so feed categories map onto chart genres.
public struct ApplePodcastGenre: Hashable, Sendable {
    public let id: Int
    public let name: String
    public let subgenres: [String]

    public static let all: [ApplePodcastGenre] = [
        ApplePodcastGenre(id: 1301, name: "Arts", subgenres: ["Books", "Design", "Fashion & Beauty", "Food", "Performing Arts", "Visual Arts"]),
        ApplePodcastGenre(id: 1321, name: "Business", subgenres: ["Careers", "Entrepreneurship", "Investing", "Management", "Marketing", "Non-Profit"]),
        ApplePodcastGenre(id: 1303, name: "Comedy", subgenres: ["Comedy Interviews", "Improv", "Stand-Up"]),
        ApplePodcastGenre(id: 1304, name: "Education", subgenres: ["Courses", "How To", "Language Learning", "Self-Improvement"]),
        ApplePodcastGenre(id: 1483, name: "Fiction", subgenres: ["Comedy Fiction", "Drama", "Science Fiction"]),
        ApplePodcastGenre(id: 1511, name: "Government", subgenres: []),
        ApplePodcastGenre(id: 1512, name: "Health & Fitness", subgenres: ["Alternative Health", "Fitness", "Medicine", "Mental Health", "Nutrition", "Sexuality"]),
        ApplePodcastGenre(id: 1487, name: "History", subgenres: []),
        ApplePodcastGenre(id: 1305, name: "Kids & Family", subgenres: ["Education for Kids", "Parenting", "Pets & Animals", "Stories for Kids"]),
        ApplePodcastGenre(id: 1502, name: "Leisure", subgenres: ["Animation & Manga", "Automotive", "Aviation", "Crafts", "Games", "Hobbies", "Home & Garden", "Video Games"]),
        ApplePodcastGenre(id: 1310, name: "Music", subgenres: ["Music Commentary", "Music History", "Music Interviews"]),
        ApplePodcastGenre(id: 1489, name: "News", subgenres: ["Business News", "Daily News", "Entertainment News", "News Commentary", "Politics", "Sports News", "Tech News"]),
        ApplePodcastGenre(id: 1314, name: "Religion & Spirituality", subgenres: ["Buddhism", "Christianity", "Hinduism", "Islam", "Judaism", "Religion", "Spirituality"]),
        ApplePodcastGenre(id: 1533, name: "Science", subgenres: ["Astronomy", "Chemistry", "Earth Sciences", "Life Sciences", "Mathematics", "Natural Sciences", "Nature", "Physics", "Social Sciences"]),
        ApplePodcastGenre(id: 1324, name: "Society & Culture", subgenres: ["Documentary", "Personal Journals", "Philosophy", "Places & Travel", "Relationships"]),
        ApplePodcastGenre(id: 1545, name: "Sports", subgenres: ["Baseball", "Basketball", "Cricket", "Fantasy Sports", "Football", "Golf", "Hockey", "Rugby", "Running", "Soccer", "Swimming", "Tennis", "Volleyball", "Wilderness", "Wrestling"]),
        ApplePodcastGenre(id: 1309, name: "TV & Film", subgenres: ["After Shows", "Film History", "Film Interviews", "Film Reviews", "TV Reviews"]),
        ApplePodcastGenre(id: 1318, name: "Technology", subgenres: []),
        ApplePodcastGenre(id: 1488, name: "True Crime", subgenres: []),
    ]

    /// Pre-2019 category names that older feeds still declare.
    private static let legacyNames: [String: Int] = [
        "games & hobbies": 1502,
        "government & organizations": 1511,
        "health": 1512,
        "science & medicine": 1533,
        "sports & recreation": 1545,
        "tech news": 1489,
    ]

    private static let idsByName: [String: Int] = {
        var ids = legacyNames
        for genre in all {
            ids[genre.name.lowercased()] = genre.id
            for subgenre in genre.subgenres where ids[subgenre.lowercased()] == nil {
                ids[subgenre.lowercased()] = genre.id
            }
        }
        return ids
    }()

    /// The top-level genre for a feed or directory category, whether it names a genre, a subgenre, or a nested path.
    public init?(category: PodcastCategory) {
        let root = category.parent?
            .components(separatedBy: " › ")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [root, category.name.trimmingCharacters(in: .whitespacesAndNewlines)].compactMap { $0 }
        guard let id = candidates.lazy.compactMap({ Self.idsByName[$0.lowercased()] }).first,
              let genre = Self.all.first(where: { $0.id == id })
        else {
            return nil
        }
        self = genre
    }

    public init(id: Int, name: String, subgenres: [String]) {
        self.id = id
        self.name = name
        self.subgenres = subgenres
    }
}
