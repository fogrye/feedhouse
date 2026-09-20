# PodKnot — SwiftUI MVP Plan

Based on **PodKnot draft → iOS 26 HIG – Screens** and its current shared components; excludes archive/review pages.

## Scope

**Proposed MVP:** add a podcast → follow → play/resume → queue → download for offline listening. Assume iPhone, iOS 26+, local-first, no account or sync.

Keep the designed **Home / Library / Up Next / Settings** tabs. Treat alternate Sketch frames as states, not separate SwiftUI screens.

## Screens to ship

| SwiftUI screen | MVP content |
|---|---|
| `HomeView` | Continue Listening and new episodes from followed shows. Reuse episode rows; omit groups and bespoke release cards. |
| `LibraryView` | Followed podcasts, local search, Add Podcast, Downloads link. Omit groups, saved moments, advanced filters, and manual podcast sorting. |
| `AddPodcastSheet` | **Default:** search by podcast name → results → preview → follow. **Secondary:** Add by RSS Link → validate/load feed → the same preview. Designed search entry/results/loading/no-results/unavailable states, plus RSS entry/ready/loading/errors and already-following handling. |
| `PodcastDetailView` | Artwork, title, publisher, follow/unfollow, episode list. Support feeds without episode artwork. |
| `EpisodeDetailView` | Metadata, expandable show notes, website link, play/resume, queue and download actions. Use the baseline RSS treatment; no enhanced-feed sections. |
| `NowPlayingView` | Artwork-derived background, title, progress, play/pause, −15/+30 seconds, preset speed, sleep timer, system audio-route picker, queue entry. Use the no-chapters layout. |
| `QueueView` | Up Next tab and player sheet share one queue body. Play next, remove, reorder, clear with confirmation; distinguish the current episode. No duplicate mini-player inside the sheet. |
| `DownloadsView` | Offline episodes, download progress, cancel/retry/remove, basic storage summary. No separate bulk-management screen. |
| `SettingsView` | Playback defaults, Downloads link, privacy/about. Native grouped form; omit unused design sections. |

**Search handoff:** use native `.searchable` and `.onSubmit(of: .search)`. Proposed public provider: [Apple iTunes Search API](https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/iTuneSearchAPI/Searching.html), with `media=podcast`, `entity=podcast`, query, country, and a bounded result limit. Map `collectionName`, `artistName`, `artworkUrl600`, and `feedUrl` to existing components; load the feed for preview details. Preserve query/results on back; distinguish no matches from network/service failure and offer retry. Do not follow unavailable feeds or duplicate existing subscriptions.

**RSS handoff:** native URL keyboard, explicit Paste action, Preview Podcast CTA, preserved input on errors, cancellable loading. Both methods share Preview → Follow → Podcast Detail; Choose Another Podcast returns to the originating method. Sketch uses sample content, not live API results; loading/error frames are reference states.

## Shared components

Build these around the existing design families—not one view per Sketch symbol variant.

| Component | Responsibility / reuse |
|---|---|
| `AppShell` | Native `TabView` with a `NavigationStack` per tab; shared player presentation and mini-player via the tab bottom accessory. |
| `ArtworkView` | Rounded-square artwork at row/header/player sizes; loading and failure placeholder. Never stretch or turn covers into circles. |
| `PodcastRow` | Artwork, podcast title, publisher/secondary metadata, disclosure. Library, directory search results, and feed preview. |
| `EpisodeRow` | Optional artwork, title, metadata, progress, playback indicator, trailing action. Home, podcast, queue, downloads. Playback, queue membership, and download status are independent—not mutually exclusive variants. |
| `PodcastHeader` | Show identity and follow button. Podcast detail and feed preview. |
| `EpisodeActionsMenu` | Shared play-next/add-to-queue, download/remove-download, mark played/unplayed, and share actions. Native `Menu`/swipe actions. |
| `MiniPlayer` | Current artwork/title, progress, play/pause, open-player action. Hidden before an episode is selected. |
| `PlaybackControls` | Play/pause and skip buttons; shared behavior with mini-player, not duplicated player state. |
| `PlaybackProgressView` | Native `Slider`, elapsed/remaining time, accessible seeking; disable seeking when duration is unknown. |
| `ContentCard` | Opaque inset container for show notes, storage summary, and informational content. |

Use native `Form`, `Section`, `Toggle`, `Picker`, `Button`, `ProgressView`, `ContentUnavailableView`, sheets, and confirmation dialogs directly. Speed and sleep controls need small native menus, not custom scrubbers or a generic component framework.

## Visual and state rules

- Grouped gray background (light reference `#F2F2F7`), opaque white content; semantic colors for dark mode. Full-width podcast/episode rows form contiguous bands. Inset cards: 18pt corners, 16pt content padding.
- Liquid Glass belongs to floating navigation/playback controls, not content rows. Prefer native iOS materials; retain the immersive player background.
- Dynamic Type, SF Symbols, 44pt minimum targets, VoiceOver labels/values, Reduce Motion and Reduce Transparency. Row heights grow with text; do not hardcode the Sketch canvas geometry.
- Cover loading, empty library/queue/downloads, no search results, missing artwork, buffering, playback failure, offline-unavailable episodes, failed downloads, and storage-full recovery. Show actionable errors, not dead controls.
- One observable playback state drives rows, mini-player, and full player. Persist follows, queue, playback position, and downloads locally; playback must continue in the background and support lock-screen controls.

## Build order and completion check

1. Surface tokens, artwork, rows, shell → Library/Add Podcast → podcast and episode detail.
2. Shared playback state → mini/full player → queue → Home.
3. Downloads → minimal Settings → accessibility and recovery states.

**MVP check:** from a fresh install, search by name, preview and follow a result; also add a real RSS URL. Confirm no-results, retry, and already-following behavior. Play an episode, switch tabs without losing playback, reorder the queue, download, play offline, and resume after relaunch. Verify large text and VoiceOver through that flow.

## Defer

Groups and group playback rules; saved moments; chapters/transcripts/enhanced RSS; statistics; themes; iCloud/gPodder sync; curated discovery/charts/recommendations (name search is in MVP); OPML import/export; automatic download policies and bulk cleanup; custom speed scrubbing. Skip standalone onboarding and usage analytics—land in an actionable empty Library. Remove deferred entry points rather than shipping placeholders.
