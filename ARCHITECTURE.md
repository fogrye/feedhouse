# PodKnot app architecture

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

## watchOS app and iPhone companion

`Apps/watchOS/PodKnotWatch/` contains the watch app. `PodKnotWatch` is a single watchOS application target embedded by `PodKnot`. Initial subscription setup comes from the iPhone app, so `WKRunsIndependentlyOfCompanionApp` is disabled. Once prepared, the watch refreshes feeds, downloads episodes, and plays its local files without a reachable phone. It has its own database and audio files, never an iPhone database path or shared media directory.

- `App/WatchRuntime` composes the existing `LibraryStore`, SwiftData schema, `DownloadService`, and `PodKnotCore` RSS client. Shared source membership in `project.yml` reuses persistence and download transactions without importing the UIKit-based iPhone runtime.
- `Features/` follows the Sketch **Draft — watchOS / Home & Library**: Home's unfinished episodes and new releases, Library, On Watch, episode details, and a compact player. There is no watch search or discovery screen. Watch-local playback requires a download; an available iPhone plays episodes from its own library without a watch download. Streaming on the Watch, complications, and watch server-account setup are not part of this version.
- Episode playback is an inline action, not a pinned footer. Now Playing is non-scrolling: centered episode/podcast artwork, a single-line title, fixed playback buttons, and a progress ring around play/pause. Overflowing titles loop continuously with a trailing fade; short titles stay still. The watch-native marquee matches the iPhone's 28 pt/s speed, 24 pt repeat gap, and two-second initial delay, and stops for Reduce Motion, inactive scenes, and the dimmed always-on display. Tapping the title opens full episode details (or iPhone Up Next while connected), with its hit target confined to the visible title viewport. Watch artwork uses episode artwork with a podcast fallback; iPhone snapshots carry the prepared episode's artwork URL. A focused native `WKInterfaceVolumeControl` consumes Digital Crown input without displaying its circular control; its origin follows the active player. The header opens iPhone Up Next while connected, or activates Watch audio output selection while offline.
- `Playback/WatchPlayer` owns AVPlayer, asynchronous long-form audio-session activation, media commands, interruption/output-disconnection handling, and persisted checkpoints. Selection restores paused. Backward seeking changes the resume cursor without deleting furthest-listened evidence. The system chooses supported audio routes; route selection and real background audio require device validation.
- `WatchApplicationDelegate` hands background URLSession grants to the shared download service. Failed/cancelled downloads can be retried; removing a download does not remove listening history.
- Playback destination follows live WatchConnectivity reachability, with no device-choice buttons. When the companion is reachable, Play and Now Playing command the iPhone; otherwise they use the Watch's downloaded episode. Selecting phone playback pauses any playing Watch audio before sending the command. On reconnection while the Watch is playing, the Watch pauses and sends its exact resume position to the iPhone only if the phone reports no active playback; the phone checks again before accepting, so loading/buffering/playing sessions cannot be overwritten by a stale watch snapshot. A lost connection never automatically starts Watch audio while the phone might still be playing: listeners can resume their downloaded episode on the Watch. Remote commands require acknowledgements and are not queued for surprise execution on reconnection. WatchConnectivity reachability is not a guarantee that a nearby iPhone with a suspended companion app can accept live controls.

`Apps/Shared/Companion/` contains the WatchConnectivity protocol and platform adapters. Phone subscription URLs bootstrap the watch, which fetches those feeds directly. Listening changes travel independently of account/server sync; deferred incoming changes survive relaunch and apply when their episode is available and not actively playing. The merge preserves backward seeks, rejects stale/duplicate checkpoints and old listening passes, and handles independently imported initial passes. Phone-side received listening changes also stage existing server-sync outbox work when an account is configured.

The `companion` listening-change origin distinguishes direct paired-device cursor replacement from ordinary `remote` server reconciliation. A companion update can reposition a paused player; a routine server checkpoint retains the established paused iPhone resume behavior. Companion-origin changes are not echoed back across WatchConnectivity. Phone playback projections drive remote publication, including the authoritative clock while the phone UI is backgrounded.

Debug watch UI fixtures use `--watch-ui-testing --watch-fixture empty|library`, with `--watch-reset` clearing only that fixture's disk store. `--watch-offline` and `--watch-download-failure` exercise network failures without touching production state. `--watch-companion-fixture` supplies an isolated remote UI scenario. Test launches disable real WatchConnectivity to prevent fixture data reaching a paired user's library; iPhone fixtures require explicit `--phone-companion-paired-smoke` to opt into a real connection.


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

It runs configured SwiftLint safety rules, all core tests, all app unit tests, seven iPhone UI smoke scenarios, the watch UI journeys, and a Release simulator build. Use `--checks lint core unit ui watch release` to select checks. `python3 scripts/validate.py --checks watch` runs just the watch journeys. `PODKNOT_TEST_DESTINATION` and `PODKNOT_WATCH_TEST_DESTINATION` override their simulator destinations; otherwise the runner selects an available iOS/watchOS 26+ simulator, preferring a booted device. Required tools: Xcode 27 with both simulator runtimes, Python 3, XcodeGen 2.46+, and SwiftLint. The script creates the empty signing configuration from its example only when the local file is absent.

Result bundles go under `.build/Validation/<timestamp>/`; derived data is reused separately. Tests run with `-collect-test-diagnostics never` and a per-test timeout. The GitHub workflow `.github/workflows/quality.yml` runs the same command on the hosted `xcode-27` image and uploads result bundles.

The UI smoke matrix covers search → follow → back, RSS preview, tab/navigation restoration, download recovery, expanded-player controls, chapter seeking, and a loopback Nextcloud-protocol exchange. This is not a deployed-server compatibility claim; `Tests/RealServer/run.py` remains the separate opt-in real-server workflow.

`Tests/PodKnotWatchUITests/WatchJourneysUITests.swift` covers download → offline playback without the phone, paused/backward-seek restoration, fixed playback controls during Crown rotation, played/unplayed persistence, download removal and failure recovery, phone-unavailable recovery, and playback-destination isolation. Its audio fixture is a playable WAV consumed by the real AVPlayer; simulator fixtures bypass hardware audio-route activation only. Remote UI fixtures test the watch interaction surface, not Bluetooth/WatchConnectivity delivery; paired physical-device testing remains necessary for radio reachability, audible volume changes, output devices, and wrist-down playback.

`LibraryStoreIntegrationTests` distinguishes generated-schema migration checks from a bundled historical binary fixture. `Fixtures/baseline-v5.store` was generated using the pre-V6 declarations from git revision `8af6020d`, not current model declarations. `scripts/generate-historical-library-fixture.py` records that provenance and refuses to overwrite the fixture; normal validation consumes the checked-in database without regenerating it.
