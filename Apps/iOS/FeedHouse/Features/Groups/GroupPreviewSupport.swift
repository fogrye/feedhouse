#if DEBUG
import SwiftUI

/// Previews of the group screens: a preview library with one group that holds the sample podcast.
struct GroupPreviewScreen<Content: View>: View {
    var memberCount = 1
    @ViewBuilder let content: (UUID) -> Content

    var body: some View {
        PreviewHost { context in
            GroupPreviewBody(context: context, memberCount: memberCount, content: content)
        }
    }
}

private struct GroupPreviewBody<Content: View>: View {
    let context: PreviewContext
    let memberCount: Int
    let content: (UUID) -> Content
    @State private var groupID: UUID?

    var body: some View {
        NavigationStack {
            if let groupID {
                content(groupID)
            }
        }
        .task {
            guard groupID == nil else { return }
            let guids = memberCount > 0 ? [context.podcast.podcastGUID] : []
            groupID = context.groups.createGroup(name: "Design & Architecture", podcastGUIDs: guids)?.id
        }
    }
}
#endif
