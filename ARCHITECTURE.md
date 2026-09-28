# iOS app architecture

The SwiftUI screens use MVVM. Each feature's `*View` owns a stable `@State` instance of its `@MainActor @Observable *ViewModel`. The view handles layout, navigation destinations, accessibility, bindings, and short-lived drawing/gesture state. Its view model owns screen state, derived presentation data, request cancellation, and guarded asynchronous user actions. `AppShellViewModel` owns dock selection, navigation paths, notification routing, and player presentation state.

View models read the current `LibraryStore`, `PlayerProxy`, `DownloadService`, and other observable services supplied by the view when computing a projection or executing an action. They do not cache snapshots: SwiftUI observation of those shared services remains live when playback, downloads, or persistence publish changes. Simple service commands can stay in the view when no screen decision is involved.

The shared services are not screen view models. `LibraryStore` publishes persisted library projections and serializes writes through `LibraryDatabase`; `PlaybackController`/`PlayerProxy` own playback; `DownloadService` manages transfers; sync and refresh services own their respective side effects. `AppRuntime` assembles these long-lived dependencies, and `PodKnotApp` injects them into the view hierarchy. Screen models do not own a second source of truth for library, queue, playback, or sync state.

Library new-episode badges and Home’s New Releases exclude the current episode and every episode in Up Next, using `LibrarySnapshot.scheduledEpisodeIDs`. Exclusion does not move the existing cutoff at the newest listened episode or make never-listened podcasts new. Queue/current changes rebuild the library list projection after a successful commit, even without a listening-progress change; removing an unlistened episode from the queue makes it eligible again.

`AddPodcastViewModel` owns its search task. Cancelling a search clears the task handle and loading flags while retaining the query and completed results. A malformed RSS submission cancels any pending request before publishing its validation error. Request identity and cancellation checks prevent superseded responses from changing screen state. `AddPodcastViewModelTests` covers cancellation of directory searches and RSS previews, plus invalid-input replacement of a pending search.

## Ownership and layout

- `App/`: application entry point, composition/runtime loader, navigation shell, UIApplication delegate, maintenance policy, and background request submission. The runtime loader belongs to the application rather than global static state.
- `Features/`: screen views and their view models, grouped into `Home`, `Library`, `AddPodcast`, `PodcastDetail`, `EpisodeDetail`, `Studio`, `Queue`, `Downloads`, `Player`, and `Settings`. Feature-specific components stay with their feature; player morph infrastructure lives in `Features/Player/Presentation/`.
- `Shared/Components/`: reusable rows, artwork, text, playback controls, progress, and dock UI. Presentation-only components take values, bindings, and actions rather than introducing view models of their own.
- `Persistence/`: database transaction owner, main-actor library facade, and immutable snapshot/list projections. `Persistence/Schema/` contains the current V6 schema and frozen historical declarations; library screens live in `Features/Library/`.
- `Playback/`: engine/controller/proxy, typed seek state, ordered persistence tasks, and system audio integration. Chapter-start selection carries its explicit offset through asynchronous selection, replay, and persisted restoration.
- `Features/Player/`: player UI and presentation, separate from the shared playback engine. Morph geometry, presentation, animation, and interaction are separate files. Each `AppShell` owns its own `PlayerMorphCoordinator` and passes that same instance into the UIKit-hosted player; no process-wide presentation singleton.
- `Services/`: shared artwork, discovery, feed refresh, notifications, and episode actions. `EpisodeActions` owns played-mutation exclusion across screens and removes queued episodes only after the played mutation commits. Screen models retain their own presentation/error state.
- `Sync/`: transport, durable reconciliation, account credentials, and exchanges. Playback is a required sync-service dependency rather than a dependency attached after initialization.
- `Downloads/`: shared download service, transfer models, and filesystem operations; the screen and its model live in `Features/Downloads/`.
- `PreviewSupport/`: Debug-only, isolated sample data and dependency composition for Xcode previews.
- `Packages/PodKnotCore/`: platform-independent ingestion, queue, and listening rules.

Directory/RSS clients are selected at the composition root and passed to discovery screen models. Debug fixtures remain there; views and discovery models do not inspect launch arguments or choose test clients.

## Persistence and asynchronous boundaries

`LibraryDatabase.perform` owns commit and rollback for each submitted operation. Repository methods accumulate publication requests; snapshots, list projections, sync requests, and listening changes reach the main actor only after the transaction succeeds. Canonical URL rewrites publish immediately. Hydrating newly fetched feed metadata does not apply listening events deferred until an active playback boundary.

Durable inbox hydration and direct reconciliation use the same remote-event ordering and wire normalization. Untrusted/future timestamps may add listening evidence, but do not advance the trusted remote head or prevent a later trusted reset.

`DownloadService` checks the originating URLSession task and transfer generation before accepting callbacks. HTTP failures are rejected before staging media. `DownloadFilesystem` owns file operations, including off-main restoration/reconciliation and rollback cleanup; database metadata is not published for a failed file commit.

Feed refresh reserves in-flight ownership before suspension and rechecks persisted eligibility when claiming each candidate, so a later scheduled batch cannot refetch a feed already refreshed by a detail request. Timeout is a failed attempt with persisted backoff; explicit cancellation is distinct. RSS metadata is accepted only from its owning XML path/namespace, and HTTP body accumulation is capped at 20 MiB.

Maintenance owns automatic cadence separately from successful remote cursor imports. Urgent playback boundaries use a short coalescing window instead of waiting for routine cadence, while still honoring server backoff. Foreground and background opportunities share power/network/backoff eligibility; explicit manual operations retain their override. Background grants run their bounded work without also spawning an automatic timer exchange. `stop()` cancels and drains owned maintenance work before teardown. Credential restoration retries interrupted cleanup without removing the committed scoped credential.

## Xcode previews

Screens and reusable visual components have co-located `#Preview` declarations guarded by `#if DEBUG`. Open a view file in Xcode, enable **Editor → Canvas**, and resume a preview using the `PodKnot` scheme and an iOS simulator destination. Named variants cover empty/populated lists, episode row states, paused/buffering playback, long text, and selected light/dark or accessibility text sizes. Interactive controls use `@Previewable @State` or the simulated player.

Service-backed views use `PreviewHost { context in ... }`. The host supplies every shared environment dependency, including the player morph coordinator, but deliberately does not add a `NavigationStack`. Available scenarios are `.populated` (default), `.empty`, `.paused`, and `.buffering`. Edit `PreviewSupport/PreviewSamples.swift` to change sample podcasts, episodes, chapters, queue, and saved playback position.

Each host owns an in-memory library, temporary download/artwork/sync directories, isolated app-storage defaults, and an in-memory credential store. Playback uses `ManualPlaybackEngine`; previews do not start the production runtime, audio session, notification permission prompts, or background maintenance. Network requests are intercepted and fail offline, including user-triggered discovery, refresh, sync, and download requests. Artwork intentionally demonstrates the fallback surface; studio feed previews demonstrate the offline error state. Production service implementations and screen view models remain unchanged.

The UIKit-backed seek bar and marquee include SwiftUI preview adapters. Player morph transition infrastructure is exercised through the app-shell preview rather than exposed as a standalone component.

## Validation

To validate a screen change, build the `PodKnot` scheme for an iOS simulator and run the relevant `PodKnotUITests` scenario. Fixture-backed UI tests launch the real app and exercise navigation, controls, and observed screen state. Run unit tests for changed domain rules separately.

`project.yml` is the source of truth for target membership; run `xcodegen generate` after adding source or test files. The generated Xcode project, local signing configuration, and `.build` verification artifacts are ignored.

Run the shared local/CI entry point:

```sh
python3 scripts/validate.py
```

It runs configured SwiftLint safety rules, all core tests, all app unit tests, seven simulator UI smoke scenarios, and a Release simulator build. Use `--checks lint core unit ui release` to select checks. `PODKNOT_TEST_DESTINATION` overrides the simulator; otherwise the runner selects an available iOS 26+ iPhone, preferring a booted device. Required tools: Xcode 27, Python 3, XcodeGen 2.46+, and SwiftLint. The script creates the empty signing configuration from its example only when the local file is absent.

Result bundles go under `.build/Validation/<timestamp>/`; derived data is reused separately. Tests run with `-collect-test-diagnostics never` and a per-test timeout. The GitHub workflow `.github/workflows/quality.yml` runs the same command on the hosted `xcode-27` image and uploads result bundles.

The UI smoke matrix covers search → follow → back, RSS preview, tab/navigation restoration, download recovery, expanded-player controls, chapter seeking, and a loopback Nextcloud-protocol exchange. This is not a deployed-server compatibility claim; `Tests/RealServer/run.py` remains the separate opt-in real-server workflow.

`LibraryStoreIntegrationTests` distinguishes generated-schema migration checks from a bundled historical binary fixture. `Fixtures/baseline-v5.store` was generated using the pre-V6 declarations from git revision `8af6020d`, not current model declarations. `scripts/generate-historical-library-fixture.py` records that provenance and refuses to overwrite the fixture; normal validation consumes the checked-in database without regenerating it.
