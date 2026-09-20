# PodKnot Player Design

## Purpose and scope

This is the implementation handoff for the iPhone MVP player. It proposes the app-side boundary between SwiftUI and playback; it creates no production code and does not change `MVP-SwiftUI-Plan.md`.

**Decision — UI observes `PlayerProxy`, never an AVPlayer, a playback session, or an engine protocol.** The predecessor work observed a laggy, duplicated rendering path. Directly binding the mini player and full player to the old manager/session risks coupling view invalidation to engine callbacks and retaining that duplicate path, so it is rejected. There is one long-lived `PlaybackController` for transport/current item/queue truth, and one long-lived `@MainActor @Observable PlayerProxy` for the UI projection and UI commands.

The MVP has one iPhone `PodKnot` app target and keeps all AVFoundation, UIKit, MediaPlayer, SwiftUI, and SwiftData code out of `PodKnotCore`. `PodKnotCore` owns only Foundation value models and pure queue/progress rules. The future watch app may reuse those rules, but has its own UI, device storage, and platform playback; it must not share an assumed SwiftData container or this iPhone proxy.

## Evidence from the predecessor

The following are **observed evidence** from `dev` at `933aba9cf68018a19f1a24fe5c8a809b5f0111f8`, not requirements to copy verbatim.

| Predecessor evidence | What it proves | Reuse / rejection for the rebuild |
|---|---|---|
| `dev:PodKnot/PodKnot/Audio/AudioManager.swift` is `@MainActor @Observable`, wraps `AVQueuePlayer`, owns the current item separately from the upcoming queue, observes periodic time at 0.5 seconds on `.main`, handles item KVO, errors, audio interruptions, remote commands, lock-screen metadata, and background auto-advance. | The behavioral seams and failure modes are real, especially completion while an item is changing. The source also correctly removes its periodic token and invalidates item KVO in `deinit`. | **Reuse the behavior**, splitting it into `AVPlayerPlaybackEngine` (platform I/O) and `PlaybackController` (authority). Do not expose `AudioManager` or `AVQueuePlayer` to a view. Reuse its queue invariant: current is not in upcoming queue. |
| `dev:PodKnot/PodKnot/Audio/QueueItem.swift` is a value type specifically kept apart from SwiftData because AVFoundation cannot safely own model objects. | Playback needs a portable, immutable-at-boundary item description. | **Reuse the value-boundary idea.** Map Core's episode/queue values into a small app playback source. Do not carry predecessor gPodder, keychain-header, or device-file details into a UI projection. |
| `dev:PodKnot/PodKnot/State/PlayerManager.swift` mostly forwards transport state and commands from `AudioManager`, but also owns sync/persistence behavior. | A forwarding facade still lets views reach engine-owned state and conflates playback with deferred gPodder synchronization. | **Reject as the UI dependency.** Keep explicit local persistence boundary calls in the new controller/`LibraryStore`; defer gPodder sync entirely. |
| `dev:PodKnot/PodKnot/State/PlaybackPresentationState.swift` already proves the useful image/palette invariant: publish fallback synchronously, then publish a real image and palette together only if item/key/generation are current. | Prewarm must be identity-driven and image/palette must never be independently rendered. | **Reuse and subsume this invariant into `PlayerProxy`.** Do not create a second presentation store. Player sheet visibility belongs to `AppShell`, not to playback truth. |
| `dev:PodKnot/PodKnot/Views/Player/PlayerView.swift` reads `@Environment(PlayerManager.self)` directly for current item, position, duration, transport, and queue; it uses `PlaybackPresentationState` only for artwork/palette and directly loads supplemental content by episode ID. | The present player has two live state sources. Its local `seekPosition` / `isSeeking` behavior is the right *shape*, but the view is still engine-bound. | **Reject direct manager environment reads.** Keep only the local scrub-draft idea. Chapters/transcripts are deferred with enhanced RSS, so no supplemental load runs when the player opens. |
| `dev:PodKnot/PodKnot/Views/Player/PlayerScrubber.swift` prevents incoming progress from changing the UIKit slider while tracking. | A draft must be owned by the control, not by global playback state. | **Reuse the interaction rule** with a native SwiftUI `Slider`: local draft during tracking; one seek on commit. |
| `dev:PodKnot/PodKnot/Views/Player/PlayerMorphCoordinator.swift`, `PlayerTransitionController.swift`, and `UIKitPlayerPresenter.swift` use a global coordinator, UIKit probes, cached artwork, cross-host snapshots, and opacity/geometry flags. | The old custom morph owns a second artwork cache and cross-tree state; it is exactly the stale/lifecycle boundary to avoid. | **Reject all three.** Initial MVP uses native presentation. Any later custom visual transition gets a local, immutable rendering proxy only—never player hosts, engine state, or a singleton coordinator. |
| `dev:docs/player-refactor-plan.md` identifies duplicate artwork/palette ownership and specifies identity-triggered prewarm. | The predecessor's deliberate direction is consistent with the rebuild. | **Reuse the stated visual invariant and delete the extra layer.** The new authority is `PlaybackController` + `PlayerProxy`, not a revived morph stack. |
| `dev:PodKnotTests/ArtworkStoreTests.swift`, `PlaybackPresentationStateTests.swift`, `AudioManagerInterruptionTests.swift`, `AudioManagerQueueTests.swift`, `AutoAdvanceRaceConditionTests.swift`, and `MiniPlayerProgressTests.swift` cover coalescing, stale artwork, interruptions, queue duplication, zero-duration completion, and progress clamping. | These are concrete regressions worth retaining as behavior, not as old implementation tests. | **Reuse their scenarios under new target names.** Do not port `dev:PodKnotTests/PlayerMorphCoordinatorTests.swift`; that tests the rejected global geometry/cache implementation. |

The predecessor's `AudioManager` also fetches lock-screen artwork through a separate image function. That path is rejected: the rebuilt lock-screen bridge and player prewarm both request the shared `ArtworkStore`, which coalesces work by artwork key.

## Authority and object lifetime

### Single-authority map

| Owner | Owns | Must not own |
|---|---|---|
| `PodKnotCore` | `EpisodeID`, portable episode/queue values, pure ordering/removal rules, progress clamping/formatting rules. | SwiftUI, UIKit, AVFoundation, `UIImage`, `MPNowPlayingInfoCenter`, SwiftData, WatchConnectivity. |
| `AVPlayerPlaybackEngine` (app-internal) | One `AVPlayer`, audio session setup, item/periodic/error/buffer notifications, remote-command and now-playing platform bridges. | SwiftUI state, queue policy, view presentation, artwork palette, `LibraryStore`. |
| `PlaybackController` (`@MainActor`, app-internal) | The only mutable current item, upcoming queue, transport/buffer/error/duration truth, direct command application, item/seek generations, engine lifetime, explicit persistence boundary calls, and updates to the proxy. | SwiftUI views, screen geometry, artwork view loading, a second display-only transport state. |
| `ArtworkStore` (shared app service) | Normalized artwork keys; memory/disk data, fetch, decode, coalesced in-flight loads, and the common fallback. | Player presentation flags, live transport, a second row cache, or a current-player prewarm started by a view. |
| `PlayerProxy` (`@MainActor @Observable`) | Read-only UI projection of controller truth, prepared current visual snapshot, direct UI action forwarding, actionable error feedback, and cancellation of its current visual-prewarm wait. | An AVPlayer/session reference, queue policy, direct persistence, direct engine observation, screen presentation, geometry, or a second current/queue authority. |
| `AppShell` | `TabView` navigation paths and the ephemeral open/closed full-player presentation state. A local optional visual-transition state. | Playback/queue truth, artwork fetching/decoding, engine observers, global transition coordination. |
| `MiniPlayer`, `NowPlayingView`, and `QueueView`’s current-item header | Render `PlayerProxy`; send proxy actions; hold only view-local interaction state such as a scrub draft. | `PlaybackController`, `AVPlayerPlaybackEngine`, direct `ArtworkStore` access, AVFoundation observers, cached transport/queue copies. |
| Generic non-current `ArtworkView` (including an episode or queue row) | Request its displayed key from the shared `ArtworkStore`; render its returned placeholder/image. | A separate cache, current-player artwork/palette ownership, playback state, or engine observers. |

Construct `ArtworkStore`, `AVPlayerPlaybackEngine`, `PlaybackController`, and `PlayerProxy` once in the iPhone app composition root. They survive tab changes, sheet presentation, and background/foreground cycles. The controller receives the engine through an **internal injectable** `PlaybackEngine` protocol solely for deterministic app tests; `AVPlayerPlaybackEngine` is its production implementation. That protocol is not a SwiftUI environment value, is not public/Core API, and is never passed to a view or view model.

`PlayerProxy` invokes matching `PlaybackController` action methods synchronously on the main actor and receives internal controller projection updates. The composition root owns both; the controller's projection callback captures the proxy weakly to avoid a retain cycle. This is a private app boundary: no UI surface receives the controller or engine, and no generic action bus or acknowledgment layer exists.

### Threading and cancellation

* `PlaybackController` and `PlayerProxy` are `@MainActor`. Every engine callback, remote command, interruption, and scene-lifecycle call enters the controller on that actor before it changes controller or proxy state. Do not make the proxy broadly `nonisolated` to appease an AVFoundation callback.
* `AVPlayerPlaybackEngine` owns the periodic-observer token strongly, all item KVO observations, and all notification/remote-command tokens. On replacement it invalidates old item observations before installing new ones. On engine teardown it calls `removeTimeObserver(_:)`, invalidates KVO, removes notification/command tokens, and clears callbacks. Its closures capture the controller weakly. This follows Apple's requirement to retain and explicitly remove a periodic observer rather than merely releasing its opaque token ([`addPeriodicTimeObserver`](https://developer.apple.com/documentation/avfoundation/avplayer/addperiodictimeobserver(forinterval:queue:using:))).
* The engine uses the main serial queue for AVPlayer callbacks; Apple documents that a concurrent queue is unsupported for the periodic observer. Controller state never mutates from an arbitrary decode/network callback.
* `ArtworkStore` does request/cache/decode/palette work away from the main actor. Its cross-isolation result is an immutable, Swift-6-safe decoded representation plus value palette; SwiftUI constructs/rendering image views on the main actor. Use the SDK's sendable immutable image representation if available for the selected Xcode; do not paper over UIKit isolation with an unchecked `Sendable` wrapper. The palette is derived from the exact decoded image before the result reaches `PlayerProxy`.
* A proxy current-visual change cancels its previous `prewarmTask` **wait**. An in-flight store request may remain to fill the shared cache; it can never publish into the proxy unless the captured generation still matches. This restriction applies only to current-player prewarm: no `View.task`, `onAppear`, mini-player tap, or full-player opening starts that work. A generic non-current `ArtworkView` may request the shared store for its own row key; it owns neither a second cache nor player artwork state.
* The proxy's observable output fields are main-actor properties. Observation only invalidates views that read a changed property; Apple documents that tracking is property-access based ([Observation](https://developer.apple.com/documentation/observation)). Keep the clock in its own property so queue/list readers never read it.

## Proxy projection and action contract

`PlayerProxy` belongs under `Apps/iOS/PodKnot/Playback`. This is a behavioral contract, deliberately not a partial Swift declaration: concrete access control and supporting value-type spelling belong with the implemented app target.

The proxy exposes these read-only projections:

* **Prepared current visual.** `prepared` is either absent or one immutable snapshot containing the episode ID plus controller item generation, metadata, artwork key, image, palette, source, and a monotonic snapshot revision. Image and palette always come from the same decoded image. This is the sole current-player visual source for `MiniPlayer`, `NowPlayingView`, and `QueueView`’s current-item header.
* **Playback.** `playback` contains the same identity, exactly one transport state (`idle`, `loading`, `playing`, `paused`, `buffering`, or `failed`), the selected rate, a duration that is either unknown or positive and finite, and an optional playback failure. `loading` means preparation is outstanding; it is not an unpausable state.
* **Clock.** `clock` contains the identity, a finite non-negative confirmed position, and a sample revision. It is the only projection changed by periodic samples. A queue row has no live clock field.
* **Queue.** `queue` contains display-ready upcoming-row projections only. The current episode is never an upcoming row.
* **Sleep timer.** `sleepTimer` is inactive, a duration selection with an absolute wall-clock deadline and finite non-negative remaining duration, or “end of current episode” tagged with that item identity. The end-of-episode mode intentionally has no fabricated deadline or countdown.
* **Action error.** `actionError` is the latest actionable rejection of a user action, with enough context to retry or correct it. A later accepted action clears it; it never rewrites confirmed transport, clock, or queue truth.

The proxy offers a matching, direct action for every MVP player control:

| UI action | Controller behavior |
|---|---|
| Play an episode / resume (`playEpisode`) | Selects the requested playable episode even when it is not in Up Next; normalizes its saved position; removes that episode from Up Next if present while leaving the other upcoming entries in order; then begins preparation and requested playback. It never adds a selected episode merely to make it playable. |
| Play/pause | The combined control selects explicit `pausePlayback` while loading/playing/buffering, `resumePlayback` while paused, and `retryPlayback` while failed. `pausePlayback` immediately clears the controller’s intent to autoplay and pauses the engine even during `loading` or `buffering`; a later prepare completion must therefore remain paused. `resumePlayback` reports an action error when there is no current item. |
| Retry failed playback (`retryPlayback`) | Re-prepares the failed current episode at its last confirmed finite, clamped position without changing the rest of Up Next. The action is available only for a retryable playback failure; artwork failure alone is not retryable playback. |
| Skip backward / forward | Requests the MVP’s −15 / +30-second offsets against the current item. The controller applies the same finite-position normalization and duration clamp as a seek. |
| Seek | Sends one local scrub draft’s target; the controller accepts only a finite target for a current item with known duration, then clamps it to the closed interval `0...duration`. |
| Play Next / Add to Queue | `playNext` uses `QueueRules` to place an eligible episode first in Up Next; `addToQueue` appends an eligible episode. Neither creates a duplicate. The current episode is not made an upcoming entry. |
| Play, remove, move, or clear an Up Next row | A selected row becomes current and is removed from Up Next; removal, move, and clear apply `QueueRules` to authoritative order. The view obtains clear confirmation before invoking the clear action. |
| Select preset speed | Accepts only a product-owned playback-rate preset that is finite and greater than zero. The controller persists the selected rate and applies it to the current engine item when playback resumes/continues; a paused item remains paused rather than reporting its selected rate as active audio output. |
| Select or cancel a sleep timer | A duration preset must be finite and greater than zero; the controller records an absolute deadline rather than decrementing persisted seconds. “End of current episode” is bound to the current item generation. Cancel clears the projection and durable timer intent immediately. |

The proxy and controller are both `@MainActor`, so these action calls are synchronous direct method calls. There are no command IDs, pending-command set, generic action bus, acknowledgments, or per-action proxy event sequences. An accepted synchronous queue/rate/timer action updates the controller and projection in that call; an invalid action sets `actionError`. Only real asynchronous work keeps a token: item preparation uses `itemGeneration`, a scrub uses its `seekGeneration`, and artwork prewarm uses its presentation generation. The transport projection’s `loading` state and the local scrub draft provide the only necessary pending affordances.

### Prepared-artwork transaction

The controller publishes a new `PlaybackIdentity` as soon as it decides a new item is current. The proxy then performs this exact transaction:

1. Increment a monotonic `presentationGeneration`; cancel the former prewarm wait.
2. Immediately assign a fallback prepared snapshot containing the new identity, metadata, shared fallback image, and matching fallback palette. This is one property assignment.
3. Start the `ArtworkStore` request for the new `(episodeID, artworkKey)` preparation key. The start condition is a new identity or a changed artwork key for that identity—**never** an expand/open action.
4. Decode/load and derive the palette from the same immutable image. A missing/failed key leaves the fallback snapshot intact.
5. On the main actor, publish the real image and its matching palette as a single replacement snapshot only when the task is not cancelled and its presentation generation, identity, and artwork key still equal the current values.

Consequences: neither endpoint can show a real cover with a fallback/old palette; a late completion for an old episode cannot recolor the new episode; and first open has only rendering work. `revision` increments for each complete snapshot replacement and is useful for deterministic accessibility/test diagnostics, not for animation coordination.

## Controller event, action, and ordering rules

### Engine events

The controller assigns an increasing `itemGeneration` before loading/replacing an engine item. The engine attaches that generation to every item-specific event: duration/buffer/status, time, seek completion, failure, and end notification. The controller discards an event unless both the engine-item identity and generation equal the current item. Accepted callbacks directly update the proxy on the main actor; there is no controller event sequence for synchronous actions or proxy updates.

This handles the race already characterized in `dev:PodKnotTests/AutoAdvanceRaceConditionTests.swift`: an old end/KVO/time callback arriving after `removeAllItems()` cannot clear or advance the new item.

The authoritative switch order is:

1. Apply the user, remote-control, auto-advance, or recovery action on `PlaybackController`’s main actor.
2. Increment `itemGeneration`, invalidate old item observers, and atomically set controller current item + upcoming queue + `loading` projection. Current is never duplicated in upcoming queue.
3. Send that coherent projection to `PlayerProxy`; it synchronously installs the new fallback snapshot and prewarms.
4. Install the new engine item and only accept callbacks carrying this generation.
5. Publish duration, buffering, clock, playing/paused, failure, and queue changes only from accepted engine/controller events.

For end of item, validate that the finished engine item is current and completion is plausible before mutating anything. A matching “end of current episode” sleep timer expires instead of auto-advancing. Otherwise mark/persist the completed item, select and remove the next upcoming item atomically, then begin the new generation. With no next item, publish stopped/idle with no current visual snapshot. A queue-empty, zero/unknown-duration, duplicate-completion, explicit "do not auto-advance", or sleep-expiration path must not advance. The old code's behavior in `AudioManager.swift` and regression scenarios in `AutoAdvanceRaceConditionTests.swift` are the behavioral reference, not its implementation structure.

### Direct actions and errors

The controller’s main actor serializes access without a command framework. Each proxy action calls the matching controller method directly. The call validates and applies controller-owned queue/rate/timer/current/loading changes before it returns; a later engine transport outcome is projected only when confirmed. A rejected action leaves confirmed transport, clock, and queue truth untouched and sets `actionError`. Queue operations run in receipt order against the controller’s authoritative queue, never against a SwiftUI list copy.

There is no optimistic transport or queue copy. The combined play/pause control chooses explicit pause, resume, or retry from confirmed projection. In particular, pause must take effect during `loading` rather than wait for preparation; the captured `itemGeneration` may complete later, but it must publish paused, not start playback. Remote and lock-screen controls enter the same named controller methods without a SwiftUI view being alive.

Preparation, seek, and artwork results are asynchronous only after their direct action has been accepted. A preparation completion is accepted only for the current `itemGeneration`; a seek completion only for matching current item and `seekGeneration`; artwork only for matching presentation generation/identity/key. An obsolete completion is discarded, not reported as a new action error.

### Time and seeking

Request `AVPlayer.addPeriodicTimeObserver` with a 0.5 **media-time** second interval. This is neither a wall-clock rate cap nor a smoothness claim: at 2× playback, callbacks can arrive more often than twice per wall-clock second. The controller accepts only the current item generation, discards non-finite samples, and deduplicates equal normalized positions. It publishes only `PlayerProxy.clock`, so views that read queue or prepared art are locally isolated from time samples. A future wall-clock cap would need an explicit coalescer; none is implied here.

Normalize every accepted position to a finite non-negative value. If a positive finite duration is known, clamp it to `0...duration`; otherwise keep the finite non-negative elapsed value but expose duration as unknown. Duration is known only when it is positive and finite. A seek target must be finite and, when duration is known, is clamped to `0...duration`; otherwise the action is rejected.

When duration is unknown, zero, negative, or non-finite:

* `PlaybackProjection.duration` is unknown.
* Show elapsed time if a finite position exists; do not manufacture remaining time or a percentage.
* Disable the seek slider and communicate "Duration unavailable" in its accessibility value. The controller rejects seek commands until a known duration arrives.

A player screen owns a local `@State` `ScrubDraft`, containing the identity/generation, slider value, and latest seek request ID. It is deliberately not `PlayerProxy` state:

1. On drag begin, capture the proxy's current identity/generation and clock into the draft.
2. While tracking, render/edit only the draft. Incoming clock events continue to update the proxy but cannot snap the slider back.
3. On release, clamp against the current known duration, create a seek command with a monotonically increasing seek generation, and retain the draft while the request is pending.
4. Clear the draft only when the controller reports a seek completion for the same item generation and seek request. Adopt the confirmed clock then. If the seek fails, announce the failure and adopt the last confirmed clock. If current identity changes, discard the draft immediately.
5. The controller ignores a seek completion unless its item generation and seek generation are still current. An old completion can never move either the new episode or a newer scrub.

This is the explicit no-snapback boundary: a local draft is the only permitted optimistic playback display; controller/engine state remains authoritative.

## Lifecycle, background, and system audio behavior

`AVPlayerPlaybackEngine` configures the spoken-word playback audio session and registers lock-screen/remote controls. It forwards every remote command to `PlaybackController`, which makes remote commands behave exactly like an in-app command without a SwiftUI view being alive. It writes `MPNowPlayingInfoCenter` from controller-confirmed identity/clock/transport; lock-screen art obtains its image through the shared `ArtworkStore`, not a view or duplicate loader.

* **Buffering/failure:** item buffer/status callbacks update the exclusive transport state. A buffering state does not pretend audio is playing; a failure retains current metadata/prepared artwork and exposes the explicit retry action. A failed artwork load is not a playback failure.
* **Interruption:** on `.began`, remember whether confirmed playback was active, pause through the engine, and publish the confirmed interrupted/paused state. On `.ended`, resume only when the system supplies `shouldResume` *and* the remembered state was playing. Never resume just because a view reappeared. This retains the predecessor behavior exercised by `AudioManagerInterruptionTests.swift`.
* **Background/lock screen:** a scene-phase adapter asks the controller to take a final engine clock sample and explicitly save playback position/current/queue/rate/sleep intent using `LibraryStore` on pause, app background, accepted seek, queue mutation, item transition, and termination-safe lifecycle boundaries. The controller owns the policy; `PlayerProxy` does not write SwiftData. Playback/remote commands continue in background audio mode. The periodic observer is not assumed to fire while suspended.
* **Sleep timer:** for a duration selection, the controller stores an absolute deadline, publishes finite `max(0, deadline - now)` remaining time from its own timer, and checks that deadline before any resume/auto-advance path and on scene reactivation. On expiry it idempotently pauses the engine, samples and normalizes the position, publishes inactive timer state, clears the durable timer intent, and persists the paused progress. If the process did not run when the deadline passed, the first such check performs that same expiration before playback can resume. For “end of current episode,” only an accepted end event with the tagged item generation pauses at the normalized endpoint, clears/persists the timer intent and progress, and does not auto-advance.
* **Restoration:** hydrate the durable current episode, selected rate, queue, saved position, and sleep intent through the controller. Replace a non-finite saved position with zero; otherwise restore `max(0, position)` and re-clamp it when a positive finite item duration becomes known. If that clamp reaches the endpoint, mark it complete but keep it paused and do not auto-advance; the next explicit play uses the normal replay position of zero. Prepare restored media paused—`isPlaying` is never persisted or inferred as a relaunch instruction. Restore a future absolute sleep deadline; expire a passed one before any resume. Restore an end-of-episode timer only when it still names the restored current episode, rebinding it to that item’s new generation; otherwise clear it.
* **Auto-advance:** the controller holds its own transition gate until a next item has either started or failed. It does not let a stale periodic/end event drain the queue. It publishes one coherent current+queue switch before the new engine state becomes visible.

## Mini/full visual boundary

`AppShell` owns a native `TabView` bottom accessory and a separate `NavigationStack` per tab, as specified by the MVP plan. It shows `MiniPlayer` only when `proxy.prepared` is non-`nil`. Both `MiniPlayer` and `NowPlayingView` render the same proxy fields; `QueueView` is one body used by the Up Next tab and Now Playing sheet. None starts or owns playback.

**Initial MVP decision:** expand from `MiniPlayer` with a native SwiftUI sheet/full-player presentation and collapse through the full player's explicit minimize control. No global coordinator, endpoint probes, `UIViewController` bridge, custom drag, artwork cache, or geometry cache is needed. Opening merely changes `AppShell`'s local presentation state and must not invoke `ArtworkStore`, decode, palette derivation, engine preparation, or supplemental content loading.

If product evidence later requires a custom mini-to-full visual transition, keep this narrow contract:

1. `AppShell` captures one immutable `PlayerRenderSnapshot` from the proxy at the action boundary. It contains the prepared snapshot plus the needed static transport/clock strings; it holds no engine, session, observable object, task, or view host.
2. A local `@State` transition enum (`closed`, `expanding(snapshot)`, `open`, `collapsing(snapshot)`) drives a throwaway `PlayerTransitionProxy` overlay that draws only that frozen snapshot. It is render-only, never writes or becomes a second state authority. It may interpolate frame/corner/opacity, but it must not load art, derive a palette, observe playback, register geometry globally, or move a live SwiftUI/UIView player host.
3. The live destination/source views remain ordinary proxy-rendering views. At completion the frozen overlay disappears and the destination takes over; if current identity changes mid-transition, cancel the visual transition and settle immediately into the target live view. Never animate stale content into a new item.
4. The reverse path follows the same rule. There is no interactive drag in the MVP; add one only after native expand/collapse is demonstrably insufficient, with its state still local to `AppShell`.

## Test handoff

These are **proposed acceptance tests** for the new targets. They do not exist yet and none has been run in this planning work.

### `Packages/PodKnotCore/Tests/PodKnotCoreTests`

Keep this target pure Foundation:

* `QueueRulesTests.testCurrentItemIsNeverInUpcomingQueueAfterSelection`
* `QueueRulesTests.testPlayNextAndAppendPreserveUpcomingOrderWithoutDuplicates`
* `ProgressRulesTests.testClampsFinitePositionAndRejectsUnknownDuration`
* `ProgressRulesTests.testRestoredPositionIsFiniteAndClampedWhenDurationBecomesKnown`

### `Tests/PodKnotTests`

Use the internal `PlaybackEngine` injection seam and deterministic `ArtworkStore` transport/decoder fakes. Assert controller/proxy behavior, never SwiftUI source layout, observer-registration wiring, or an implementation-forwarding path.

* `PlayerProxyTests.testPreparedSnapshotPublishesArtworkAndPaletteTogether` — fallback then real are each complete pairs from one image.
* `PlayerProxyTests.testCurrentIdentityPrewarmsAndOpeningUsesThePreparedSnapshot` — current identity starts prewarm; opening a player surface neither starts a second request nor replaces the prepared visual.
* `PlayerProxyTests.testLateArtworkCompletionForEarlierGenerationIsIgnored` — switch A→B while A waits; B remains intact.
* `PlayerProxyTests.testPeriodicClockSampleLeavesVisibleQueueAndPreparedSnapshotUnchanged` — a time sample changes the clock but not the consumer-visible queue or current visual.
* `PlayerProxyTests.testStaleEngineEventIsIgnoredAfterCurrentItemGenerationChanges` — old duration/end/buffer event cannot alter B.
* `PlayerProxyTests.testActionErrorLeavesConfirmedTransportAndQueueUntouched` — an invalid direct action exposes recovery without fictional state or rollback.
* `PlayerProxyTests.testStaleSeekCompletionCannotOverwriteNewItemDraft` — seek A, change item or issue a later seek, then complete old seek.
* `PlaybackControllerTests.testPlayUnqueuedEpisodeResumesFiniteClampedSavedPosition`
* `PlaybackControllerTests.testPlayNextAndAddToQueueApplyAuthoritativeQueueRules`
* `PlaybackControllerTests.testPresetRatePersistsAndAppliesWithoutUnpausing`
* `PlaybackControllerTests.testRetryRestartsFailedCurrentEpisodeWithoutChangingUpNext`
* `PlaybackControllerTests.testSleepDeadlinePausesPersistsProgressAndClearsIntent`
* `PlaybackControllerTests.testEndOfEpisodeSleepPausesCurrentAndDoesNotAutoAdvance`
* `PlaybackControllerTests.testRestorePreparesPausedAndExpiresPastSleepDeadlineBeforeResume`
* `PlaybackControllerTests.testUnknownDurationRejectsSeek`
* `PlaybackControllerTests.testInterruptionResumesOnlyWhenSystemAllowsAndPlaybackWasActive`
* `PlaybackControllerTests.testBackgroundBoundaryExplicitlyPersistsConfirmedPosition`
* `PlaybackLifecycleTests.testReleasedPlaybackDoesNotDeliverObsoleteCallbacks` — after replacement/release, a controlled old-engine callback leaves the active consumer-visible projection unchanged.
* `ArtworkStoreTests.testConcurrentSameKeyRequestsCoalesceAndUseOneDecodedAsset` — preserves the valuable predecessor scenario from `dev:PodKnotTests/ArtworkStoreTests.swift`.

### `Tests/PodKnotUITests`

Launch with deterministic bundled audio/artwork and a controlled test engine—never external RSS/audio—and test consumer-observable behavior:

* `NowPlayingFlowUITests.testMiniPlayerOpensAndMinimizesWithSamePreparedEpisode`
* `NowPlayingFlowUITests.testCurrentItemChangeWhileMiniPlayerVisibleShowsNewPreparedSnapshot`
* `NowPlayingFlowUITests.testUnknownDurationDisablesSeek`
* `NowPlayingFlowUITests.testScrubbingHoldsDraftUntilMatchingSeekCompletion`
* `NowPlayingFlowUITests.testQueueEditsRemainConsistentBetweenUpNextTabAndPlayerSheet`
* `NowPlayingFlowUITests.testPresetSpeedRemainsSelectedAcrossPauseAndResume`
* `NowPlayingFlowUITests.testSleepTimerShowsDeadlineAndRemainingThenPausesAtExpiry`
* `NowPlayingFlowUITests.testRelaunchShowsPausedRestoredProgress`
* `NowPlayingFlowUITests.testDismissedAndRecreatedPlayerAppliesEachPlaybackEventOnce`
* `NowPlayingFlowUITests.testReduceMotionUsesNonMovingExpandCollapse`

For the visual boundary, use deterministic reference states for the initial fallback, prepared-art open, repeated open/minimize, interruption, current-item change during transition, missing artwork, Dynamic Type, and Reduce Motion. Follow the [design handoff's accessibility and motion contract](Design-Handoff.md#native-surface-rules) and [canonical identifiers](Design-Handoff.md#proposed-deterministic-ui-test-fixture-and-accessibility-contract); those IDs are behavioral selectors, not geometry assertions.

### Measurement boundary

This proposal reports no measured performance result and sets no runtime timing, throughput, or frame-rate budget. No runtime, build, test, or performance measurement was performed for this design document.

## Primary references

* Apple, [AVPlayer `addPeriodicTimeObserver(forInterval:queue:using:)`](https://developer.apple.com/documentation/avfoundation/avplayer/addperiodictimeobserver(forinterval:queue:using:)): callback timing, serial queue restriction, strong token lifetime, and required removal.
* Apple, [Observation](https://developer.apple.com/documentation/observation) and [`Observable`](https://developer.apple.com/documentation/observation/observable): property-access observation used by the `@MainActor @Observable` UI projection.
* Predecessor behavioral sources: `dev:PodKnot/PodKnot/Audio/AudioManager.swift`, `dev:PodKnot/PodKnot/Audio/QueueItem.swift`, `dev:PodKnot/PodKnot/State/PlayerManager.swift`, `dev:PodKnot/PodKnot/State/PlaybackPresentationState.swift`, `dev:PodKnot/PodKnot/Views/Player/PlayerView.swift`, `dev:PodKnot/PodKnot/Views/Player/PlayerScrubber.swift`, `dev:PodKnot/PodKnot/Views/Player/PlayerMorphCoordinator.swift`, `dev:PodKnot/PodKnot/Views/Player/PlayerTransitionController.swift`, `dev:PodKnot/PodKnot/Views/Player/UIKitPlayerPresenter.swift`, `dev:docs/player-refactor-plan.md`, and the predecessor tests named in the evidence table.
