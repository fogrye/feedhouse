import Foundation

/// History, pushed from any tab: the Library's History shortcut opens it showing everything, Continue Listening's
/// See All opens it on the episodes in progress.
struct HistoryRoute: Hashable {
    var filter: HistoryViewModel.Filter = .all
}
