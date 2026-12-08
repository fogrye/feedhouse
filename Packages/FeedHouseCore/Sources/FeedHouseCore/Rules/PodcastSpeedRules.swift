import Foundation

/// A speed the listener settled on in one episode.
public struct PodcastSpeedChoice: Codable, Equatable, Sendable {
    public let episodeGUID: String
    public let rate: Double

    public init(episodeGUID: String, rate: Double) {
        self.episodeGUID = episodeGUID
        self.rate = rate
    }
}

/// Learns a podcast's starting speed from the speeds the listener picks in its episodes.
public enum PodcastSpeedRules {
    /// Episodes at about the same speed before the podcast adopts it.
    public static let episodesToLearn = 3
    /// How far apart two speeds may be and still count as the same speed.
    public static let tolerance = 0.1

    private static let sameRateEpsilon = 0.001

    public struct Outcome: Equatable, Sendable {
        /// What to store for the podcast, oldest first.
        public let choices: [PodcastSpeedChoice]
        /// The speed the podcast should now start at, when the listener has settled on one.
        public let learnedRate: Double?

        public init(choices: [PodcastSpeedChoice], learnedRate: Double?) {
            self.choices = choices
            self.learnedRate = learnedRate
        }
    }

    /// Adds a settled choice to a podcast's history. Picking the podcast's own start speed again clears the
    /// history; each episode keeps only its latest choice; only the trailing run of choices within `tolerance`
    /// of the newest counts. When that run reaches `episodesToLearn`, the newest speed is learned.
    public static func record(
        _ choice: PodcastSpeedChoice, after choices: [PodcastSpeedChoice], startRate: Double
    ) -> Outcome {
        guard abs(choice.rate - startRate) >= sameRateEpsilon else {
            return Outcome(choices: [], learnedRate: nil)
        }
        let history = choices.filter { $0.episodeGUID != choice.episodeGUID } + [choice]
        var runStart = history.count - 1
        while runStart > 0, abs(history[runStart - 1].rate - choice.rate) <= tolerance + 1e-6 {
            runStart -= 1
        }
        let run = Array(history[runStart...])
        if run.count >= episodesToLearn {
            return Outcome(choices: [], learnedRate: choice.rate)
        }
        return Outcome(choices: run, learnedRate: nil)
    }
}
