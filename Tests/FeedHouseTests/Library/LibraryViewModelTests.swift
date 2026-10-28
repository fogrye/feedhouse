import Foundation
import XCTest
@testable import FeedHouse

@MainActor
final class LibraryViewModelTests: XCTestCase {
    func testGroupFilterResetsToAllWhenItsGroupIsGone() {
        let kept = UUID()
        let gone = UUID()
        let viewModel = LibraryViewModel()

        viewModel.filter = .group(kept)
        viewModel.dropMissingGroupFilter(groupIDs: [kept])
        XCTAssertEqual(viewModel.filter, .group(kept))

        viewModel.filter = .group(gone)
        viewModel.dropMissingGroupFilter(groupIDs: [kept])
        XCTAssertEqual(viewModel.filter, .all)
        XCTAssertFalse(viewModel.isFiltering)
    }

    func testOtherFiltersSurviveGroupChanges() {
        let viewModel = LibraryViewModel()
        viewModel.filter = .downloaded
        viewModel.dropMissingGroupFilter(groupIDs: [])
        XCTAssertEqual(viewModel.filter, .downloaded)
    }
}
