import Foundation
import XCTest
@testable import FeedHouseCore

final class PodcastSpeedRulesTests: XCTestCase {
    private func choice(_ episode: String, _ rate: Double) -> PodcastSpeedChoice {
        PodcastSpeedChoice(episodeGUID: episode, rate: rate)
    }

    /// Records the choices in order, as the app does, and returns the final outcome.
    private func record(_ choices: [PodcastSpeedChoice], startRate: Double = 1) -> PodcastSpeedRules.Outcome {
        var outcome = PodcastSpeedRules.Outcome(choices: [], learnedRate: nil)
        for next in choices {
            outcome = PodcastSpeedRules.record(next, after: outcome.choices, startRate: startRate)
            if outcome.learnedRate != nil { break }
        }
        return outcome
    }

    func testThreeEpisodesAtAboutTheSameSpeedLearnTheNewestAndClearHistory() {
        let outcome = record([choice("a", 1.5), choice("b", 1.5), choice("c", 1.4)])

        XCTAssertEqual(outcome.learnedRate, 1.4)
        XCTAssertEqual(outcome.choices, [])
    }

    func testADifferentSpeedBreaksTheRun() {
        let outcome = record([choice("a", 1.5), choice("b", 2.0), choice("c", 1.5)])

        XCTAssertNil(outcome.learnedRate)
        XCTAssertEqual(outcome.choices, [choice("c", 1.5)])
    }

    func testTheSameEpisodeChosenRepeatedlyCountsOnce() {
        let outcome = record([choice("a", 1.5), choice("a", 1.5), choice("a", 1.5)])

        XCTAssertNil(outcome.learnedRate)
        XCTAssertEqual(outcome.choices, [choice("a", 1.5)])
    }

    func testChoosingTheStartSpeedClearsTheHistory() {
        let outcome = record([choice("a", 1.5), choice("b", 1.0), choice("c", 1.5)])

        XCTAssertNil(outcome.learnedRate)
        XCTAssertEqual(outcome.choices, [choice("c", 1.5)])
        XCTAssertEqual(PodcastSpeedRules.record(choice("b", 1.0), after: [choice("a", 1.5)], startRate: 1).choices, [])
    }

    func testSpeedsWithinATenthAreTheSameSpeedAndFurtherApartAreNot() {
        let near = PodcastSpeedRules.record(choice("b", 1.6), after: [choice("a", 1.5)], startRate: 1)
        let far = PodcastSpeedRules.record(choice("b", 1.7), after: [choice("a", 1.5)], startRate: 1)

        XCTAssertEqual(near.choices, [choice("a", 1.5), choice("b", 1.6)])
        XCTAssertEqual(far.choices, [choice("b", 1.7)])
    }

    func testAnEpisodesLaterChoiceReplacesItsEarlierOne() {
        let outcome = PodcastSpeedRules.record(
            choice("a", 2.0), after: [choice("a", 1.5), choice("b", 1.5)], startRate: 1
        )

        XCTAssertNil(outcome.learnedRate)
        XCTAssertEqual(outcome.choices, [choice("a", 2.0)])
    }
}
