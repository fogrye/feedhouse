# PodKnot implementation and verification handoff

## Status and non-goals

This is a **future implementation plan**, not an implementation report. The
worktree contains the design documents (`MVP-SwiftUI-Plan.md` and `docs/`), but
no PodKnot app/package targets, test bundles, XcodeGen configuration, fixtures,
commands, or screenshot evidence. Everything named below is planned and
unexecuted. Do not add a watch target, gPodder/account code,
`WatchConnectivity`, third-party packages, compatibility shims, or test
scaffolding for deferred features. Do not commit unless asked.

The rebuild has one iPhone app target, **PodKnot** (iOS 26+, Swift 6), plus one
local package product/target, **PodKnotCore**, at `Packages/PodKnotCore`. The
app source root is `Apps/iOS/PodKnot`, with `Library`, `Playback`, `Home`,
`AddPodcast`, `PodcastDetail`, `EpisodeDetail`, `NowPlaying`, `Queue`,
`Downloads`, `Settings`, `Shared/Components`, and `Services`; app tests are
`Tests/PodKnotTests`, UI tests are `Tests/PodKnotUITests`, and package tests are
`Packages/PodKnotCore/Tests/PodKnotCoreTests`. `project.yml` is the planned
XcodeGen source of truth; `PodKnot.xcodeproj` is generated and never hand-edited.

### Evidence read for this handoff

- **Observed:** the MVP screen list, error states, and end-to-end acceptance
  flow are in [`MVP-SwiftUI-Plan.md`](../MVP-SwiftUI-Plan.md), especially the
  screen table, visual rules, and MVP check.
- **Observed predecessor patterns (read-only, not copied wholesale):**
  - `dev:PodKnotTests/RSSConditionalFetchTests.swift` injects an ephemeral
    `URLSession` with a `URLProtocol` and asserts request/response semantics.
  - `dev:PodKnotTests/RSSParserTests.swift`,
    `dev:PodKnotTests/ArtworkStoreTests.swift`,
    `dev:PodKnotTests/QueuePersistenceRoundTripTests.swift`,
    `dev:PodKnotTests/AutoAdvanceRaceConditionTests.swift`,
    `dev:PodKnotTests/AudioManagerInterruptionTests.swift`,
    `dev:PodKnotTests/OfflinePlaybackTests.swift`, and
    `dev:PodKnotTests/ColdStartRestoreTests.swift` show proven failure domains:
    irregular RSS, artwork cache behavior, restore, auto-advance races,
    interruptions, and local-file routing.
  - `dev:PodKnotUITests/PodKnotUITestCase.swift` launches deterministic
    scenarios with environment variables and retains failure screenshots;
    `dev:PodKnotUITests/LibraryUITests.swift`,
    `dev:PodKnotUITests/PlaybackPresentationUITests.swift`, and
    `dev:PodKnotUITests/QueueUITests.swift` show useful semantic UI assertions.
  - `dev:scripts/ui-common.sh`, `dev:scripts/ui-build.sh`, and
    `dev:scripts/ui-test.sh` show the prior targeted `xcodebuild` workflow and
    attachment export. The new project uses the commands in this document,
    not those scripts.
- **Decision:** retain the useful test shapes above, but cut the predecessor's
  gPodder, account, onboarding, watch, chapters, transcript, and timing-heavy
  test surface. Do not port tests that assert architecture, source text, or a
  fixed delay. In particular, the predecessor uses sleeps in places; this
  rebuild must not.

Apple references that constrain the planned seams:
[ModelContainer](https://developer.apple.com/documentation/swiftdata/modelcontainer)
(the container owns configured storage and `save()` persists through it),
[URLProtocol](https://developer.apple.com/documentation/foundation/urlprotocol),
[URLSessionDownloadDelegate](https://developer.apple.com/documentation/foundation/urlsessiondownloaddelegate),
[AVPlayer](https://developer.apple.com/documentation/avfoundation/avplayer), and
[XCUIApplication.launchEnvironment](https://developer.apple.com/documentation/xcuiautomation/xcuiapplication/launchenvironment).

## Boundaries that make tests cheap and meaningful

### Product boundaries (decisions)

| Area | Concrete production owner | Testable contract |
| --- | --- | --- |
| Value and network core | `PodKnotCore`: Foundation-only `FeedID`, `EpisodeID`, podcast/episode values, directory/RSS parsing and clients, queue and progress rules | Inputs and typed results/errors are values; no SwiftUI, UIKit, AVFoundation, SwiftData, WatchConnectivity, or app globals enter the package. |
| Persistence | App-side `LibraryStore`, with a local SwiftData `ModelContainer` and explicit saves | Public operations are follow/unfollow, persist queue/current position, set download metadata, and restore a snapshot. Unfollow removes only the subscription; it never implicitly deletes progress, queue entries, downloads/files, or a current/queued episode. |
| Playback | `PlaybackController` is the single transport/current/queue authority; `AVPlayerPlaybackEngine` is its concrete AVFoundation adapter | Controller receives engine events, applies Core queue/progress rules, persists via `LibraryStore`, then publishes a value projection. The engine never owns the queue. |
| UI playback | `@MainActor @Observable PlayerProxy` | SwiftUI reads and commands **only** the proxy. Its independent prepared, playback, clock, queue, sleep-timer, and action-error projections make periodic clock updates local. The proxy calls `PlaybackController` directly on the main actor; no command-ID/ack bus exists. A local view scrub draft survives periodic ticks until the direct seek completion returns. |
| Artwork | App-side `ArtworkStore` | One shared loading/decoding/cache owner returns a prepared image plus palette snapshot or the common placeholder; rows and player do not fetch/derive separately. |
| Downloading | App-side `DownloadService` plus a background `URLSession` delegate | Delegate callbacks become named progress/finish/error/restore events. The service atomically moves a completed temporary file, records a relative local filename only after the move and save, and publishes download state. A save failure preserves the prior mapping/file and leaves a newly moved file explicitly unreferenced for cleanup. |

**Download callback boundary:** synchronously move the temporary `location` to a unique app-owned same-volume staged URL inside `urlSession(_:downloadTask:didFinishDownloadingTo:)` before returning. Only then enqueue the finish event or actor hop, passing the staged URL and `EpisodeID`. Never enqueue the original temporary URL for later processing. A move failure emits an error and leaves prior state intact; asynchronous persistence follows the existing save/cleanup policy. This follows Apple's [temporary-file lifetime requirement](https://developer.apple.com/documentation/foundation/urlsessiondownloaddelegate/urlsession(_:downloadtask:didfinishdownloadingto:)).

The only intentional test seams are constructor-injected `URLSession` for Core
networking, a temporary `ModelContainer` configuration for `LibraryStore`, an
internal fake `PlaybackEngine` plus manually advanced event gates and wall clock
for the controller, and app launch fixtures. These are narrow behavior seams,
not runtime frameworks or service locators. Production still constructs
`AVPlayerPlaybackEngine`, the production `URLSession`, and the local container.

The initial MVP expands the mini player with a native SwiftUI full-player sheet.
No custom transition is required. If later evidence requires one, `AppShell`
may use a local immutable rendering proxy that owns no player host, engine,
`PlayerProxy`, task, or geometry cache; it is never a second authority.

### Shared integration contract

Before parallel work starts in a phase, the integration owner writes the
following value contracts and one owning module. Parallel branches may consume
those contracts but may not create a second representation.

1. **Stable domain identity:** `FeedID` is a stable local identity created when
   a follow is stored. Requested and effective feed URLs are separate network
   aliases for redirect/deduplication, never identity keys. `EpisodeID` is the
   feed-scoped RSS GUID, with a deterministic feed-scoped fallback when no
   usable GUID exists. Queue and download records reference these identities.
2. **Typed loading outcome:** directory search and RSS preview distinguish
   `success`, `noResults`, invalid input, transport/service failure, HTTP
   failure, and invalid/unavailable feed. UI maps the typed outcome to visible
   states; it never infers errors from text.
3. **`LibrarySnapshot`:** the store supplies follows, episode progress,
   current item, ordered queue, and download metadata. Every mutation ends in
   an explicit save before success is published. Unfollow changes only the
   subscription record; deletion of a download or playback state is a separate
   explicit action.
4. **Proxy projections and direct actions:** `PlaybackController` supplies the
   playback, clock, queue, sleep-timer, and action-error projections;
   `PlayerProxy` prepares the current visual through `ArtworkStore`. The proxy
   directly calls the controller for play/resume, pause, retry, −15/+30, seek,
   preset rate, sleep select/cancel, play-next, enqueue, remove, move, and clear.
   There is no command-ID/ack bus. Item, seek, and artwork generations reject
   stale asynchronous results; SwiftUI has no other live playback dependency.
5. **`DownloadSnapshot`:** each item exposes queued/downloading progress,
   downloaded local availability, failed/retryable state, or cancelled state;
   storage-summary and space failures are explicit. A successful record has a
   file that exists at its stored relative path.
6. **UI fixture contract:** the UI-test runner sets
   `XCUIApplication.launchEnvironment` only:
   `PODKNOT_UI_TESTING=1`, `PODKNOT_RESET_STATE=1` only for fresh scenario
   seeding, and `PODKNOT_SCENARIO=<scenario>`. A persistence relaunch omits
   `PODKNOT_RESET_STATE`; there are no `-fixture` flags or aliases. The actual
   app process reads these keys only through DEBUG-only
   `Apps/iOS/PodKnot/UITestFixtures/UITestFixtureCatalog.swift`, excluded from
   Release, then seeds its normal store/controller/proxy boundaries. Release
   contains neither the catalog nor fixture controls.

Freeze these contracts at each phase boundary. The phase integration owner
merges consumers only after the producer's focused tests are green; contract
changes require changing all consumers and the affected fixtures together.

## Planned tests and fixtures

All names in this section are future files. `Package.swift` gives
`PodKnotCoreTests` the test-only resource declaration `.process("Fixtures")`;
its XML/JSON fixtures load through `Bundle.module`. `PodKnotCore` has no
production resources, and neither production Core nor the Release app carries
test fixtures.

### Core package: `Packages/PodKnotCore/Tests/PodKnotCoreTests`

| Planned file / selector | Fixture and observable assertion |
| --- | --- |
| `ValueModelTests.swift` — `ValueModelTests/testFeedAndEpisodeIdentityAreStable` | A stored local `FeedID` survives requested→effective redirect alias changes; two feeds with the same GUID remain distinct; a missing GUID derives the same feed-scoped `EpisodeID` fallback on repeated decode. |
| `RSSFeedParserTests.swift` — `RSSFeedParserTests/testMinimalValidFeedMapsPodcastAndPlayableEpisode` | `Fixtures/minimal-feed.xml`, loaded through `Bundle.module`, produces title, requested feed URL, GUID, enclosure URL, duration where present, and an episode eligible for the MVP list. |
| `RSSFeedParserTests.swift` — `testFeedWithoutEpisodeArtworkUsesPodcastArtworkOrNil` | A feed with no item image preserves the absence/fallback decision; it does not invent a URL. |
| `RSSFeedParserTests.swift` — `testMalformedXMLAndItemWithoutEnclosureAreUnavailableNotCrashes` | `Fixtures/malformed-feed.xml` yields the typed parse failure; `Fixtures/no-enclosure.xml` yields a preview with an unplayable item omitted or marked unavailable according to the frozen contract. |
| `RSSFeedParserTests.swift` — `testDuplicateAndMissingGUIDsGetStableFeedScopedIdentity` | `Fixtures/duplicate-and-missing-guid.xml` cannot collapse two distinct episodes or make a restored queue point at another feed. |
| `DirectoryClientTests.swift` — `testSearchBuildsBoundedPodcastRequestAndMapsResults` | An ephemeral `URLSessionConfiguration` whose `protocolClasses` contains `StubURLProtocol` sees `media=podcast`, `entity=podcast`, country, query, and bounded limit; fixture JSON maps collection, artist, artwork, and requested feed URL. |
| `DirectoryClientTests.swift` — `testSearchSeparatesEmptyResultsTransportHTTPAndDecodeFailures` | Deterministic per-test protocol routes return `[]`, `URLError`, non-2xx response, and malformed JSON; assertions inspect the distinct typed outcomes and retry eligibility. |
| `FeedClientTests.swift` — `testPreviewTracksRequestedAndEffectiveURLsWithoutChangingFeedIdentity` | A redirect response records requested and effective network URLs as aliases while the later follow creates one independent local `FeedID`. |
| `FeedClientTests.swift` — `testPreviewUsesProtocolResponseAndDoesNotFollowUnavailableFeed` | The in-process route returns valid RSS, invalid RSS, 404, and cancellation; only a valid preview can produce a follow command. No live service is contacted. |
| `StubURLProtocolTests.swift` — `testConcurrentTestRoutesDoNotReceiveEachOthersRequestsOrResponses` | Two simultaneous ephemeral sessions use different test route tokens; each observes only its own request/response and teardown removes both routes. |
| `QueueRulesTests.swift` — `testPlayNextRemoveMoveClearAndCurrentItemInvariants` | Pure input/output tests verify play-next ordering, no duplicate current item, remove/reorder, clear's retained/current policy, and the current item is distinguishable. |
| `QueueRulesTests.swift` — `testCompletionAdvancesOnceAndStopsAtEnd` | Controlled completion event advances exactly one episode, rejects stale/zero-duration completion, and leaves an empty queue with no phantom current item. |
| `ProgressRulesTests.swift` — `testResumeAndCompletionThresholdsAreBounded` | Resume position clamps to known duration, unknown duration disables seeking, and completion is only emitted at the agreed boundary. |

`StubURLProtocol` is test support only. Each test owns a unique route token,
handler, request recording, and teardown; a token-keyed actor registry may
locate that route, but there is no static mutable "current handler." A route
records its request before delivering the selected response/error and has no
delay: the test releases the captured request explicitly. This preserves the
useful predecessor `RSSConditionalFetchTests.swift` shape without real
iTunes/RSS calls, cross-test contamination, or `Thread.sleep`. Core tests use
`swift test`, not an iOS test host.

### App unit and integration tests: `Tests/PodKnotTests`

| Planned file / selector | Required behavior proof |
| --- | --- |
| `LibraryStoreIntegrationTests.swift` — `LibraryStoreIntegrationTests/testExplicitSaveAndReloadRestoresFollowQueueCurrentPositionAndDownloadMetadata` | Create a unique temporary on-disk `ModelContainer`, follow a podcast, set current episode/position, order queue, and record a downloaded relative filename; explicitly save, construct a new `LibraryStore` over the same URL, and assert exact `FeedID`/`EpisodeID`s, order, position, and status. Delete the temp directory in teardown. |
| `LibraryStoreIntegrationTests.swift` — `testRedirectAliasesDeduplicateWithoutChangingStableFeedID` | Follow a requested URL redirected to an effective URL, refresh through either alias, reload, and assert exactly one follow retains its original local `FeedID`. |
| `LibraryStoreIntegrationTests.swift` — `testUnfollowPersistsWithoutDeletingPlaybackQueueProgressOrDownload` | After unfollow and reload, the subscription is absent while the current/queued episode, progress, download record, and downloaded file remain. |
| `LibraryStoreIntegrationTests.swift` — `testDuplicateFollowDoesNotDuplicateRows` | Following a preview twice leaves exactly one stored subscription and returns the already-following outcome. |
| `ArtworkStoreTests.swift` — `testConcurrentSameArtworkFetchesOnceAndPublishesPreparedImageAndPalette` | A controlled in-process image response is released once; concurrent consumers get the same prepared snapshot. |
| `ArtworkStoreTests.swift` — `testMissingOrFailedArtworkPublishesSharedFallback` | A decode/transport failure returns the visible placeholder snapshot without a second request or a crashed row/player. |
| `PlaybackControllerTests.swift` — `testControllerIsSoleQueueAndCurrentAuthorityAcrossPlayNextMoveRemoveAndCompletion` | A fake engine records commands; Core rules determine one ordered queue/current state, then the controller persists and publishes coherent prepared/playback/queue projections. |
| `PlaybackControllerTests.swift` — `testCompletionAndLateEngineCallbacksAdvanceOnlyOnce` | Test-controlled completion and callback gates deliver stale then current events; exactly one advance occurs and the expected next episode remains. No wall-clock wait. |
| `PlaybackControllerTests.swift` — `testInterruptionResumesOnlyIfPreviouslyPlaying` | Inject interruption begin/end events; the fake engine resumes only when transport was playing and resume is allowed. |
| `PlaybackControllerTests.swift` — `testPlayUnqueuedEpisodeResumesFiniteClampedSavedPosition` | Direct `playEpisode` selects an episode absent from Up Next, restores its finite clamped saved position, and begins playback; the separate cold-restoration path remains paused. |
| `PlaybackControllerTests.swift` — `testRateSleepAndRetryCommandsReachEngineOnce` | Direct `@MainActor` proxy/controller calls set a finite preset rate while paused, keep transport paused until explicit resume applies that rate, select/cancel a sleep deadline, and retry a failed item once; fake-engine calls and confirmed projections expose each result. |
| `PlaybackControllerTests.swift` — `testSleepDeadlineAndEndOfCurrentPausePersistAndClear` | A manual wall clock reaches an absolute deadline, and a separately gated end event reaches an item-bound timer; each pauses, persists normalized progress, and clears its timer without auto-advance. |
| `PlaybackControllerTests.swift` — `testReplacingCurrentItemStopsObsoleteEngineCallbacks` | Release the old fake-engine item, emit its queued tick/completion, and assert it cannot change the new current item or queue. |
| `PlayerProxyTests.swift` — `testPreparedSnapshotPublishesArtworkAndPaletteTogether` | The proxy's observed value never exposes the new episode with the old image/palette. |
| `PlayerProxyTests.swift` — `testStaleSeekCompletionCannotOverwriteNewItemDraft` | Start a seek, switch generation/current episode, then release the old completion; the proxy remains on the new item and local scrub draft. |
| `PlayerProxyTests.swift` — `testPeriodicClockUpdatesDoNotReplaceQueueProjection` | Manually emit media clock events while the queue is stable; only the `clock` projection changes. |
| `PlayerProxyTests.swift` — `testSleepProjectionShowsRemainingAndClearsAtExpiry` | A manual wall clock advances an absolute deadline; the observable timer reports finite remaining time, then expiry pauses, persists normalized progress, and clears the projection. |
| `PlayerProxyTests.swift` — `testRecreatedPlayerConsumersDoNotDuplicateControllerActions` | Recreate a mini/full-player consumer around one proxy, issue one visible action, and observe one controller/engine action and state transition. |
| `AVPlayerPlaybackEngineIntegrationTests.swift` — `testBundledLocalAudioPlayPauseSeekAndEndAreProjected` | Use a short copyright-clear audio fixture in the app test bundle with real `AVPlayer`. Await readiness/end notifications (never sleep), then assert play, pause, direct seek completion, completion callback, and observer cleanup. This is an adapter smoke, not a UI binding test. |
| `DownloadServiceTests.swift` — `testDelegateProgressFinishMovesFileThenPersistsRelativeLocalPath` | Drive the delegate adapter's progress/finish event with a test temporary file. Assert bytes/progress, atomic move, explicit save, and local availability after a store reload. |
| `DownloadServiceTests.swift` — `testFinishCallbackStagesFileBeforeReturnAndProcessesOnlyStagedURL` | Hold asynchronous finish processing, invoke the actual delegate adapter callback with a temporary audio file, and let it return. Remove/invalidate the original temporary URL if it still exists; then release processing. Assert exact audio bytes remain playable/readable from the app-owned staged URL and the saved mapping points there. A deferred move or an event carrying the original URL must fail this test. |
| `DownloadServiceTests.swift` — `testSaveFailurePreservesPriorMappingAndStagesNewFileForCleanup` | Inject the save failure after a completed-file move; the old record/file remains valid and the new unreferenced file is discoverable for cleanup rather than falsely reported downloaded. |
| `DownloadServiceTests.swift` — `testRemoveDownloadRestoresStagedFileWhenRecordRemovalSaveFails` | Stage a file for removal, fail the record-removal save, and assert the mapping/file are restored; a successful retry removes both. |
| `DownloadServiceTests.swift` — `testRestoreDropsMissingFileAndKeepsValidCompletedFile` | Seed one existing and one missing relative filename; restore marks the latter retryable/unavailable without treating it as downloadable. |
| `DownloadServiceTests.swift` — `testDelegateErrorCancelRetryAndSpaceFailureHaveDistinctStates` | Controlled errors yield cancelled (not retry error), retryable transport failure, and actionable storage-full state. A recoverable free-space provider then permits retry and completion. |
| `DownloadServiceTests.swift` — `testRestoredBackgroundTaskDescriptionMapsToScopedEpisode` | A recreated background task maps its persisted `taskDescription` to the intended `EpisodeID`; an absent/invalid mapping is surfaced and never assigned to a different episode. |
| `AppRestorationIntegrationTests.swift` — `testOfflineQueuePlaybackRestoresPausedWithoutAutoplay` | Reload store/controller/proxy using a downloaded local fixture. Current item, queue order, finite clamped position, and local availability restore, but transport is paused and no engine play command occurs until an explicit resume. |

`FakePlaybackEngine`, manual engine-event gates, and `ManualWallClock` are
internal test support in `Tests/PodKnotTests/Support`. They let tests release a
media clock tick, seek completion, item failure, end notification, or wall-time
deadline deliberately. Do not use `Task.sleep`, `DispatchQueue.asyncAfter`, or
a timeout as a positive assertion. XCTest expectations may have a bounded
failure timeout only while waiting for a deliberately released event or actual
AVPlayer readiness.

For downloads, deterministic tests cover the app's delegate-to-`DownloadService`
adapter and filesystem/save behavior. They do not claim that `URLProtocol` can
prove background-session scheduling or system relaunch; production uses a real
background `URLSession`, and the physical-device gate below proves that
lifecycle.

### UI tests: `Tests/PodKnotUITests`

`PodKnotUITestCase` has one launch helper. It terminates the app, assigns only
`XCUIApplication.launchEnvironment`, and launches:

```swift
[
  "PODKNOT_UI_TESTING": "1",
  "PODKNOT_SCENARIO": scenario,
  // "PODKNOT_RESET_STATE": "1" only for a fresh seed
]
```

For a persistence relaunch, it terminates and relaunches with
`PODKNOT_UI_TESTING=1` and the scenario but omits `PODKNOT_RESET_STATE`.
It passes no `-fixture`, `-fixtureScenario`, or other launch arguments. The
runner cannot read or inject fixture objects into the app: in DEBUG the actual
app process alone uses `UITestFixtureCatalog` to seed the normal
`LibraryStore`, `PlaybackController`, `PlayerProxy`, and download state.
Release excludes that source and all fixture controls.

Canonical scenarios are:

- `emptyLibrary`: first-run local state, no selected episode. Its deterministic
  add/preview route can be reached only through the ordinary Add Podcast UI.
- `populated`: followed show, episode list, Home continuation, queue, and
  prepared artwork snapshot.
- `playerPaused`: **Field Atlas — “What the forest remembers”**, duration
  `1979`, position `768`, selected and paused.
- `directorySearch`: deterministic directory result and valid feed preview.
- `searchNoResults`, `directoryFailure`, and `rssFailure`: respectively empty
  search, retryable directory error retaining query, and retryable RSS error
  retaining entered URL.
- `alreadyFollowing`: preview identity already has one subscription.
- `downloadFailure` and `storageFull`: deterministic download failure/recovery
  and space-recovery states.
- `offlineDownloaded` and `offlineUnavailable`: network unavailable with,
  respectively, a valid local file or none.
- `buffering`, `playbackFailure`, `unknownDuration`, and `missingArtwork`:
  visible player recovery/unknown-duration/placeholder states.

The following test names are future-only; design-handoff names are included
verbatim, with supporting acceptance selectors added below:
`AppShellUITests.testEmptyLibraryShowsAddPodcastCallToAction`,
`AddPodcastUITests.testNameSearchPreviewAndFollow`,
`AddPodcastUITests.testRSSValidationErrorPreservesInput`,
`PodcastDetailUITests.testPodcastDetailShowsEpisodesWithoutEpisodeArtwork`,
`EpisodeDetailUITests.testBaselineEpisodeDetailActions`,
`PlayerUITests.testMiniPlayerOpensProxyDrivenPlayer`,
`QueueUITests.testQueueBodyReordersAndClearRequiresConfirmation`,
`DownloadsUITests.testDownloadsRetryAndStorageRecovery`,
`SettingsUITests.testSettingsContainsOnlyMVPSections`,
`AccessibilityUITests.testAddPodcastSearchExposesAccessibleResult`, and
`AccessibilityUITests.testPlayerProgressIsAccessibleAndAdjustable`.

The canonical accessibility identifiers are:

- Player: `player.mini` (open action), `player.nowPlaying` (full-player
  container), `player.progress` (native seek slider), `player.playPause`,
  `player.skipBackward`, `player.skipForward`, and `player.queue`.
- Other screens: `library.addPodcast`, `directory.search`,
  `directory.result.atlas`, `podcast.follow`, `queue.list`, `queue.clear`,
  `downloads.list`, `downloads.retry`, and `settings.root`; rows use
  `queue.row.<episodeID>` and `download.row.<episodeID>`.

Labels and values are localized user-facing semantics, separate from these
stable identifiers. Give each interactive control one canonical identifier:
do not ship aliases or test both spellings.

| Planned UI selector | Scenario and consumer-observable assertion |
| --- | --- |
| `PodKnotUITests/AppShellUITests/testEmptyLibraryShowsAddPodcastCallToAction` | `emptyLibrary`: Home/Library/Up Next/Settings tabs exist; Library has the actionable empty state and `library.addPodcast`. Attach **Empty Library**. |
| `PodKnotUITests/AppShellUITests/testShellNavigationSurvivesSameProcessTabSwitch` | `emptyLibrary`: navigate within the Library tab, switch tabs and return in the same process, and observe that navigation path. This does not require tab or deep-navigation restoration after a cold launch. |
| `PodKnotUITests/AppShellUITests/testTabSwitchPreservesSeparateNavigationAndPlayback` | Phase 3 only, `playerPaused`: navigate in Library, switch Home/Up Next/Settings and back in the same process, and observe the Library path plus unchanged paused proxy title/position. It makes no cold-launch tab claim. |
| `PodKnotUITests/HomeUITests/testHomeEpisodeTapOpensDetailWithoutChangingCurrent` | `populated`: tapping a non-current Home row opens its episode detail and leaves the current proxy/mini-player unchanged; only that detail's explicit Play changes current. Attach **Home populated**. |
| `PodKnotUITests/HomeUITests/testContinueListeningAndNewEpisodesReflectSnapshot` | `populated`: Home exposes continuation and new episodes from follows; tapping a row opens detail without changing the current item until explicit Play. |
| `PodKnotUITests/LibraryUITests/testLocalSearchAndDownloadsLink` | `populated`: local library search filters followed podcasts without a directory request; the Downloads link opens `downloads.list`. |
| `PodKnotUITests/AddPodcastUITests/testNameSearchPreviewAndFollow` | `directorySearch`: submit through `directory.search`, assert `directory.result.atlas` title/publisher/value, open preview, follow with `podcast.follow`, then observe one Library subscription and same-process back navigation retaining results/query. Attach **Add Podcast results**. |
| `PodKnotUITests/AddPodcastUITests/testRSSValidationErrorPreservesInput` | `rssFailure`: use the explicit Paste action, preview, observe visible error/retry and unchanged entered URL. A valid preview's **Choose Another Podcast** returns to the originating RSS input state. |
| `PodKnotUITests/AddPodcastUITests/testNoResultsAndAlreadyFollowingAreDistinct` | `searchNoResults` shows no-results rather than unavailable; `alreadyFollowing` disables/relabels follow and leaves one Library row. `directoryFailure` separately exposes its retryable error and retained query. |
| `PodKnotUITests/PodcastDetailUITests/testPodcastDetailShowsEpisodesWithoutEpisodeArtwork` | `populated` and `missingArtwork`: header exposes metadata, description, and follow state; follow/unfollow changes the Library subscription while existing playback/download state remains accessible, and an episode row has the standard placeholder rather than an empty hit target. |
| `PodKnotUITests/EpisodeDetailUITests/testBaselineEpisodeDetailActions` | Phase 4 only: episode detail exposes show notes, website, explicit play/resume, play-next/add-to-queue, download/remove-download, mark played/unplayed, and share. Each action is asserted through resulting queue/download/progress or visible native affordance—not wiring. |
| `PodKnotUITests/PlayerUITests/testMiniPlayerOpensProxyDrivenPlayer` | Start `emptyLibrary` with no current item. Reach the fixture podcast through Add Podcast, follow it, open episode detail, and tap explicit Play; only then does `player.mini` appear. Open its native sheet and observe `player.nowPlaying`, title, `player.playPause`, `player.skipBackward`, `player.skipForward`, finite speed selection without unpausing, sleep controls, route-picker affordance, `player.queue`, and `player.progress`. Attach **Player no-chapters**. |
| `PodKnotUITests/PlayerUITests/testPausedFixtureRestoresClampedPositionWithoutAutoplay` | `playerPaused`: open `player.mini`, observe `player.nowPlaying` with Field Atlas / “What the forest remembers”, duration `1979`, position `768`, accessible progress and transport/queue controls, paused state, and no spontaneous playback. Attach **Player no-chapters**; explicit Play is required. |
| `PodKnotUITests/PlayerUITests/testBufferingPlaybackFailureAndUnknownDurationAreActionable` | `buffering`, `playbackFailure`, and `unknownDuration` show status/retry where applicable; retry reaches the direct proxy/controller path, unknown duration disables seek with a clear value, and playback failure has a recovery action. |
| `PodKnotUITests/PlayerUITests/testNativePlayerSheetRendersPreparedProxySnapshot` | Open/minimize the native sheet and observe title/artwork semantic values from the prepared proxy snapshot after ordinary element-state settling. It requires no custom visual transition. |
| `PodKnotUITests/QueueUITests/testQueueBodyReordersAndClearRequiresConfirmation` | `populated`: edit queue order/remove/play-next in Up Next and observe the resulting order/current marker in the player sheet; edit/clear in the sheet and observe the tab. `queue.clear` requires confirmation before rows disappear. This tests both consumers, never source structure. |
| `PodKnotUITests/DownloadsUITests/testDownloadsRetryAndStorageRecovery` | `downloadFailure` and `storageFull`: `downloads.list`, progress/state, cancel/retry/remove, storage summary, and recovery are visible. `downloads.retry` changes only when the fixture releases success. `offlineDownloaded` uses local playback; `offlineUnavailable` explains unavailable playback. |
| `PodKnotUITests/SettingsUITests/testSettingsContainsOnlyMVPSections` | Change a playback default, relaunch without reset, and observe it persists; Settings shows Downloads, privacy/about, and no deferred groups/sync/watch/account entry point. |
| `PodKnotUITests/AccessibilityUITests/testAddPodcastSearchExposesAccessibleResult` | Large-text launch has a discoverable search/result/follow route with useful labels, values, and 44-point actions; assert semantic accessibility, not raw hierarchy or spoken VoiceOver output. |
| `PodKnotUITests/AccessibilityUITests/testPlayerProgressIsAccessibleAndAdjustable` | `player.progress` exposes elapsed/duration value, accepts accessibility increment/decrement, and exposes the updated confirmed value. |
| `PodKnotUITests/RestorationUITests/testRelaunchOfflineQueuePlaybackRestoresPaused` | `offlineDownloaded`: set progress/queue, terminate, then relaunch without reset. Current item, queue, finite clamped position, paused transport, and local availability restore. It makes no tab or deep-navigation restoration claim. |

UI tests may use `waitForExistence` and accessibility semantic values to wait for
a real state transition. They must not use `sleep`, coordinates as an
assertion, source-string inspection, pixel comparison, or automated VoiceOver
speech as functional proof. Each failure attaches a screenshot for human
review at normal/light, dark, and large-text settings; screenshot review is not
a brittle image-diff gate.

## Sequential green phases

A phase is green only after its integration boundary, focused commands, and
required screenshot attachment gate below succeed. It must build the stated
product increment; it cannot claim a UI test whose store/playback/download
producer belongs to a later phase. The listed slices are parallel only after
the boundary is frozen; the integration owner resolves contract changes and
assembles the working slice. Never parallel-edit the same fixture or project
file.

| Phase | Parallel ownership after the boundary | Shared contract / integration boundary | Green behavior |
| --- | --- | --- | --- |
| 0 — project and test spine | **Build owner:** `project.yml`, `xyz.kuvshynov.PodKnot.next` target family, Core test resources. **UI owner:** DEBUG-only fixture catalog/launch helper and `emptyLibrary`. | Swift tools 6.2; `PodKnotCoreTests` processes `Fixtures` via `Bundle.module`; production Core has none. Fixture keys enter only the DEBUG app process, and `UITestFixtureCatalog.swift` is excluded from Release. | Generated shell imports Core, loads no fixture in Release, and runs the empty Library call-to-action UI increment. |
| 1 — Core ingestion, rules, and shell navigation | **Core/network owner:** parser, clients, token-isolated `StubURLProtocol`, RSS/JSON fixtures. **Rules owner:** queue/progress values. **Shell owner:** tabs, local navigation, empty/loading/error surfaces. | Core exports typed directory/feed outcomes and rules; the shell consumes them without `LibraryStore`, follow/save, playback, or downloads. | Parser/request/error/rule selectors and the same-process shell-navigation UI selector pass. Discovery, preview, and follow are not green claims yet. |
| 2 — Library, discovery/preview/follow, and artwork | **Store owner:** SwiftData models/`LibraryStore` save/reload and identity tests. **Feature owner:** Library, directory/RSS discovery, preview, follow/unfollow, Podcast detail. **Artwork owner:** shared prepared snapshot/cache. | Stable local `FeedID`, feed-scoped `EpisodeID`, URL aliases, explicit save, and non-destructive unfollow are fixed. | Discovery, preview, error/retry, and follow are complete; Podcast detail proves metadata/description/follow and placeholder behavior. No play, queue, or download action assertion is green in this phase. |
| 3 — Playback, player, queue, and Home | **Playback owner:** controller, event gates/wall clock, real bundled-audio adapter smoke. **Player owner:** direct proxy/controller actions and native sheet. **Queue/Home owner:** consumer-coherent queue and Home. | `PlaybackController` alone owns current/queue; proxy prepared/playback/clock/queue/sleep/error projections and item/seek/artwork generations are fixed. Native sheet is the MVP; an optional frozen rendering proxy is not required. | Play unqueued episode/resume, pause/rate/sleep/seek/retry, stale-event, paused restore, mini/full player, queue tab/sheet coherence, and Home row-detail behavior pass. |
| 4 — Downloads, full episode actions, settings, and restoration | **Download owner:** `DownloadService` background delegate adapter, filesystem/space/save-failure/restore tests. **Store owner:** download persistence/reload. **Feature owner:** Downloads, Settings, and full Episode Detail actions. | A completion moves atomically then saves; save/remove failures retain data integrity. `taskDescription` maps only scoped episode identity; restore reconciles files and remains paused. | Download cancel/retry/recovery and offline routing pass; now that playback and downloads exist, all Episode Detail actions, Settings, and cold restore behavior are asserted. |
| 5 — acceptance and release gates | **Accessibility owner:** Dynamic Type semantics plus manual VoiceOver/Reduce Motion/Transparency validation. **Reliability owner:** deterministic failure/restoration coverage. **Release owner:** privacy-manifest/required-reason audit and Release build. | No new product abstraction. Fix only acceptance failures through existing Core/store/controller/proxy boundaries; the privacy manifest declares only APIs actually found in the release audit. | Every checklist behavior has a deterministic observable assertion where automatable, an inspected screenshot where visual, manual/device evidence where system/VoiceOver behavior is involved, and a Release build after privacy validation. |

## Builder command protocol (future execution)

### Simulator prerequisite

**Observed environment evidence:** XcodeGen 2.46.0 and Xcode 27.0
(27A266a) are installed. The deployment target remains iOS 26+; installed
Xcode does not raise it. Simulator enumeration failed with exit 72 because
CoreSimulator loaded service **1051.55** while the framework is **1171.7**,
and restarting the service was operation-not-permitted. This is a local runtime
blocker, not an app failure. Do not repair it as part of PodKnot work and do
not claim any app test ran.

After the environment owner repairs CoreSimulator, enumerate again and select a
currently listed **Shutdown** iPhone UDID; leave other booted devices alone:

```sh
xcrun simctl list devices available
export SIMULATOR_UDID='<UDID printed by the repaired command>'
test -n "$SIMULATOR_UDID"
xcrun simctl boot "$SIMULATOR_UDID"
xcrun simctl bootstatus "$SIMULATOR_UDID" -b
```

Use the following common values after that prerequisite:

```sh
export PHASE=0 # set to the phase being run
export DERIVED_DATA="$PWD/.build/PodKnot"
export DESTINATION="platform=iOS Simulator,id=$SIMULATOR_UDID"
export RESULT_ROOT="$DERIVED_DATA/results"
cp -n Config/Signing.xcconfig.example Config/Signing.xcconfig
xcodegen generate --spec project.yml
```

`project.yml` follows Architecture's ignored `Config/Signing.xcconfig`
contract. A simulator build sets `CODE_SIGNING_ALLOWED=NO` and never supplies a
made-up `DEVELOPMENT_TEAM`; a developer adds their real local team only for a
signed device build/archive.

For **every phase**, regenerate after a `project.yml` change, build its actual
increment, run focused Core/app selectors, and run at least one focused
`-only-testing` UI command. Add another focused command for each independently
changed behavior; "one" is a minimum, never a cap. Record every UI test's
result bundle and export its screenshot attachments for human review. These
are future commands, not executed output.

```sh
# Incremental iOS build for the phase
xcodebuild -project PodKnot.xcodeproj -scheme PodKnot \
  -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO build

# Package selector; use this for a Core change
swift test --package-path Packages/PodKnotCore \
  --filter PodKnotCoreTests.RSSFeedParserTests/testMinimalValidFeedMapsPodcastAndPlayableEpisode

# One focused app/UI behavior: keep the .xcresult and extract its attachments.
mkdir -p "$RESULT_ROOT"
export RUN_RESULTS="$(mktemp -d "$RESULT_ROOT/phase-${PHASE}.XXXXXX")"
export RESULT_BUNDLE="$RUN_RESULTS/ui.xcresult"
export ATTACHMENT_DIR="$RUN_RESULTS/attachments"
xcodebuild -project PodKnot.xcodeproj -scheme PodKnot \
  -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  -resultBundlePath "$RESULT_BUNDLE" \
  -only-testing:PodKnotUITests/AppShellUITests/testEmptyLibraryShowsAddPodcastCallToAction \
  test
xcrun xcresulttool export attachments --path "$RESULT_BUNDLE" \
  --output-path "$ATTACHMENT_DIR"
open "$ATTACHMENT_DIR"
```

Phase-specific focused selectors (each UI entry is supplied to the command
above as `-only-testing:<selector>`):

| Phase | Core/app selector | Required focused UI selector / attachment |
| --- | --- | --- |
| 0 | `PodKnotCoreTests.ValueModelTests/testFeedAndEpisodeIdentityAreStable` | `PodKnotUITests/AppShellUITests/testEmptyLibraryShowsAddPodcastCallToAction` — **Empty Library** |
| 1 | `PodKnotCoreTests.DirectoryClientTests/testSearchBuildsBoundedPodcastRequestAndMapsResults`, `PodKnotCoreTests.StubURLProtocolTests/testConcurrentTestRoutesDoNotReceiveEachOthersRequestsOrResponses`, and `PodKnotCoreTests.QueueRulesTests/testCompletionAdvancesOnceAndStopsAtEnd` | `PodKnotUITests/AppShellUITests/testShellNavigationSurvivesSameProcessTabSwitch` |
| 2 | `PodKnotTests/LibraryStoreIntegrationTests/testRedirectAliasesDeduplicateWithoutChangingStableFeedID` and `PodKnotTests/LibraryStoreIntegrationTests/testUnfollowPersistsWithoutDeletingPlaybackQueueProgressOrDownload` | `PodKnotUITests/AddPodcastUITests/testNameSearchPreviewAndFollow` — **Add Podcast results**; `PodKnotUITests/PodcastDetailUITests/testPodcastDetailShowsEpisodesWithoutEpisodeArtwork` — **Podcast fallback layout** |
| 3 | `PodKnotTests/PlaybackControllerTests/testPlayUnqueuedEpisodeResumesFiniteClampedSavedPosition`, `PodKnotTests/PlayerProxyTests/testStaleSeekCompletionCannotOverwriteNewItemDraft`, and `PodKnotTests/AVPlayerPlaybackEngineIntegrationTests/testBundledLocalAudioPlayPauseSeekAndEndAreProjected` | `PodKnotUITests/PlayerUITests/testMiniPlayerOpensProxyDrivenPlayer` — **Player no-chapters**; `PodKnotUITests/QueueUITests/testQueueBodyReordersAndClearRequiresConfirmation`; `PodKnotUITests/HomeUITests/testHomeEpisodeTapOpensDetailWithoutChangingCurrent`; `PodKnotUITests/AppShellUITests/testTabSwitchPreservesSeparateNavigationAndPlayback` |
| 4 | `PodKnotTests/DownloadServiceTests/testSaveFailurePreservesPriorMappingAndStagesNewFileForCleanup`, `PodKnotTests/DownloadServiceTests/testRestoredBackgroundTaskDescriptionMapsToScopedEpisode`, and `PodKnotTests/AppRestorationIntegrationTests/testOfflineQueuePlaybackRestoresPausedWithoutAutoplay` | `PodKnotUITests/EpisodeDetailUITests/testBaselineEpisodeDetailActions`; `PodKnotUITests/DownloadsUITests/testDownloadsRetryAndStorageRecovery` — **Downloads recovery**; `PodKnotUITests/SettingsUITests/testSettingsContainsOnlyMVPSections`; `PodKnotUITests/RestorationUITests/testRelaunchOfflineQueuePlaybackRestoresPaused` |
| 5 | `PodKnotTests/PlaybackControllerTests/testSleepDeadlineAndEndOfCurrentPausePersistAndClear` | `PodKnotUITests/AccessibilityUITests/testAddPodcastSearchExposesAccessibleResult`; `PodKnotUITests/AccessibilityUITests/testPlayerProgressIsAccessibleAndAdjustable` — **large-text player** |

The full deterministic suite runs once only after all phases are green:

```sh
swift test --package-path Packages/PodKnotCore
xcodebuild -project PodKnot.xcodeproj -scheme PodKnot \
  -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO test
```

For Phase 5, audit the release target and dependencies against Xcode's current
privacy-manifest/required-reason validation, record the actual accessed APIs
and approved reasons, and include only those declarations in
`Apps/iOS/PodKnot/Resources/PrivacyInfo.xcprivacy`. Then run the Release gate:

```sh
xcodebuild -project PodKnot.xcodeproj -scheme PodKnot \
  -configuration Release -destination "$DESTINATION" \
  -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO build
```

No release privacy claim, simulator run, app build, test, result bundle, or
screenshot extraction has occurred during this design work.

## Final MVP acceptance checklist

### Deterministic test evidence

- [ ] Fresh `emptyLibrary` install has actionable Library, all four tabs, and
  no standalone onboarding. Same-process tab navigation survives; no persisted
  tab or deep-navigation restoration is required.
- [ ] Name search sends the bounded podcast directory request, maps a result,
  preserves query/results on same-process back navigation, previews a feed,
  follows it once, and distinguishes no results from retryable directory
  failure. RSS entry preserves input and distinguishes its retryable failure
  without a partial follow.
- [ ] Feed identity is an opaque stable local `FeedID`; requested/effective
  URLs only deduplicate redirects. Feed-scoped GUID `EpisodeID`s cannot collide
  across feeds, including missing-GUID fallbacks.
- [ ] Podcast detail shows metadata, description, follow state, and episode
  rows with shared artwork fallback. Unfollow removes only the subscription;
  current/queue/progress/download/file state remains intact.
- [ ] Once Phases 3–4 have their producers, Episode Detail supports explicit
  play/resume, play-next/add-to-queue, download/remove-download, mark
  played/unplayed, show notes, website, and share through observable state.
- [ ] Tapping a Home episode opens detail without changing current playback;
  only explicit Play changes the current episode.
- [ ] One proxy drives rows, mini player, native full-player sheet, Home, and
  queue. The UI has no direct engine/session binding; stale item/seek/artwork
  completions cannot overwrite current state, and periodic media samples change
  only the clock projection.
- [ ] Now Playing has prepared artwork, progress, play/pause, −15/+30, finite
  preset speed without unpausing, absolute-deadline/end-of-current sleep,
  route-picker affordance, and queue entry. Unknown duration disables seek;
  buffering/failure/retry are actionable; no chapters UI is added.
- [ ] `playerPaused` presents Field Atlas / “What the forest remembers” at
  duration 1979 and position 768 paused. Cold restore clamps finite position,
  preserves selected rate/timer intent correctly, and never autoplays.
- [ ] Up Next and the player sheet both expose consumer-observable queue
  changes: play-next/remove/reorder/clear appear in the other surface, current
  is distinct, clear is confirmed, and completion advances once.
- [ ] Downloads show progress, cancel/retry/remove, storage summary,
  retryable failure, storage-full recovery, completed-file restore, and local
  offline playback. Atomic move/save/remove failures preserve the prior
  record/file state; missing files are never falsely playable.
- [ ] Follows, queue, current position, and download metadata survive explicit
  save/reload. Cold relaunch restores only current/queue/position paused and
  downloaded availability—not tabs or deep navigation.
- [ ] Settings has playback defaults, Downloads link, privacy/about only; no
  gPodder/account, watch, groups, analytics, or other deferred entry point.
- [ ] Accessibility UI tests prove semantic labels/values, 44-point controls,
  adjustable progress, large-text growth, and usable search/follow flow. They
  do not claim VoiceOver speech or pixel verification; VoiceOver remains a
  manual device gate.
- [ ] Before Release, the actual accessed APIs and dependencies have passed
  Xcode's privacy-manifest/required-reason audit; the manifest declares no
  speculative collection, tracking, or API reason.

### Separate live-service and device gates (never CI prerequisites)

1. **Real directory/RSS smoke:** on a networked simulator or device, manually
   search a real podcast with the public provider, preview/follow it, then add
   a real RSS URL supplied at run time. Confirm a live no-results/service error
   is described rather than misclassified. This is an end-to-end smoke; CI
   network tests remain `URLProtocol`/fixture based. Do not bake a third-party
   feed URL or service credential into a test.
2. **Offline/restoration smoke:** download an episode, force the device
   offline, play it, move/reorder queue, terminate/relaunch, and verify the
   restored paused current item, position, queue, and local route. Do not
   require restored tab or deep-navigation state.
3. **Background-download device gate:** on a physical device, begin a real
   `xyz.kuvshynov.PodKnot.next.downloads` transfer, background the app, and let
   the system terminate/relaunch it. Verify
   `application(_:handleEventsForBackgroundURLSession:completionHandler:)`
   reconnects the session, `taskDescription` maps only the intended
   `EpisodeID`, the delegate stages the file before its callback returns, and
   asynchronous processing saves only that staged URL. The completion handler
   runs only after `DownloadService` drains restored events and saves. Exercise
   user-visible cancel and retry, then verify a valid restored task/file state.
   This gate uses real background scheduling, never a fake `URLProtocol`.
4. **Force-quit boundary:** a user force-quit does not guarantee background
   callbacks, transfer completion, or system relaunch. Do not report this as a
   supported completion guarantee; on the next foreground launch, reconcile
   known task/file/record state and expose any retryable outcome.
5. **Audio/device gate:** use physical headphones/Bluetooth and speaker route;
   test route picker, interruption/resume, lock-screen/remote controls, and
   background continuation. The AVPlayer bundled-local-audio test is not proof
   of these OS integration behaviors.
6. **Accessibility/device gate:** run the MVP flow with VoiceOver, largest
   supported Dynamic Type, Reduce Motion, Reduce Transparency, light/dark
   appearance, and inspect the specified screenshot attachments. Manually
   verify focus order and spoken values rather than relying on identifiers.
7. **Performance gate:** use a realistic subscribed library and queue on a
   device; scroll Home/Library/queue, open/close player, and seek repeatedly.
   Observe no main-thread hitch, stale artwork flash, runaway network request,
   or unbounded memory/file growth. Profile only if this gate shows a problem.

## Explicitly deferred test work

When a watch app exists, it gets its own UI/device storage/platform playback
and tests while importing `PodKnotCore`; it must not assume a shared SwiftData
container or reuse iPhone playback UI tests. When gPodder sync exists, add its
own authenticated transport, conflict, cancellation, and integration tests at
that time. Neither area gets a target, fake, environment key, fixture, or CI
selector in this MVP.
