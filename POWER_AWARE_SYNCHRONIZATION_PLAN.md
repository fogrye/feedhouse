# Local-first state and power-aware synchronization

## Context
Rework PodKnot so playback, subscriptions, queue, downloads, restoration, and local listening state work without a sync server. A configured gPodder-compatible server is an optional source and destination for subscriptions/listening: establish a full baseline on first connection, then exchange bounded incremental updates. Reconcile remote-only information, preserve local unsubscribe and listening intent, support relistening, and reserve routine full repair for external power. Independently check followed RSS feeds roughly hourly on battery and deliver local notifications for newly discovered episodes, even with no sync account; iOS suspended/background execution remains best-effort.
“Without a server” means without a gPodder sync service. RSS discovery/streaming still needs access to podcast hosts; fully offline verification uses cached metadata and downloaded audio. This is an execution plan: repository code, builds and tests have not been changed/run during planning.

## Confirmed implementation findings
- Preserve the existing MainActor `LibraryStore.submit` FIFO and off-main `LibraryDatabase.perform` commit/rollback/publication boundary.
- Replace coupled session/progress persistence: `setPlaybackState` can overwrite episode progress without creating a dirty marker, while `setPlayed` changes only the episode. Canonical snapshot throttling also permits stale restoration.
- Current sync drops unmatched remote actions before cursor advancement, reconstructs mutable payloads from markers, discards URL rewrites, uses globally keyed credentials, and gates offline restoration on network success. These require transactional changes, not UI patches.
- Current lifecycle has no power/network monitor or notifications; RSS refresh is startup/sync-coupled. Reuse conditional `RSSClient` ingestion, but make discovery and authorization independent of sync.

## Approach

Implement the steps in order. Keep `LibraryStore` as the MainActor observable facade and `LibraryDatabase` as the only SwiftData owner. Playback never awaits network work. Replace the two sync request queues with one serialized exchange pump; RSS discovery is a separate service and can proceed when sync is absent, offline, unauthenticated, or failing. Pure listening reconciliation belongs in PodKnotCore; transport normalization and iOS scheduling stay in the app.

### 1. Migrate durable state without resetting the library

Before editing persistent model layouts, preserve V1–V5 store fixtures generated with the current schemas under `.build/LocalFirstMigrationBaseline`, including a V5 store with followed/unfollowed feeds, progress/completion, queue/download metadata, credentials pointer inputs, and pending markers. Reuse `LibraryStoreIntegrationTests.seedLegacyStore`/existing V4 seeding patterns in a disposable migration harness. Do not copy a live user's database or delete a store on migration failure.

Leave every existing top-level persistent class and V1–V5 schema declaration **unchanged** as historical layouts; do not move/rename their classes or append new fields to shared old types. Add `SchemaV6` with nested current model classes retaining the same leaf entity names, and append the V5→V6 lightweight stage. Move runtime database fetches/construction to V6-qualified types (private `LibraryDatabase` aliases may shorten those qualifications); old classes remain only for migration/legacy fixtures, not runtime compatibility. All new fields on existing entities have optional/default values. Open captured pre-change stores to verify actual entity/checksum continuity; migration failure is a bug, never permission to reset.

Extend the current persisted records with:
- Episode: `listenPassID: String?`, `listenPassStartedAt: Date?`, `furthestProgress: Double = 0`, `playedState: Bool?`, `completedAt: Date?`, `listeningUpdatedAt: Date?`, `lastLocalSeekAt: Date?`, `observedDuration: Double?`, `controlRevision: Int64 = 0`, and `localRevision: Int64 = 0`. Keep `progress` as the one precise persisted resume-position column; construct the immutable `ListeningState` value from these scalar columns rather than encoding canonical state on every checkpoint. Bootstrap rows with nil `listenPassID` before publishing: preserve progress, set furthest progress to that value, infer initial played using the existing 95% rule only when duration is known, seed timestamps from `lastListenedAt`/pending marker time, and persist a stable pass UUID. No server is needed.
- Podcast: `localSubscriptionRevision: Int64 = 0`, `localSubscriptionChangedAt: Date?`, `notificationsEnabled: Bool = false`, `notificationBaselineReady: Bool = false`, `lastFeedCheckedAt: Date?`, `lastFeedAttemptAt: Date?`, `feedFailureCount: Int = 0`, and `nextFeedAttemptAt: Date?`. Preserve unsubscribe tombstones and notification preference across refollow; reset alert baseline on refollow.
- Account: `credentialKey: String?`, `serverKindRaw: String?`, `baselineComplete: Bool = false`, and `needsFullRepair: Bool = false`; retain genuine pull cursors. Add generation-scoped `StoredSyncDomainRecord` for the two domains: key, generation, domain, last successful exchange, failure count, retry date, and error code/message. Aggregate health is derived, never written by one domain on behalf of another.
- Evolve `SchemaV6.StoredSyncMarkerRecord` into the durable outbox without renaming its persisted entity: retain key/generation/domain/entity/time fields; add `kindRaw: String?`, `localRevision: Int64 = 0`, `passID: String?`, `payloadData: Data?`, and `blockedReason: String?`. New keys are immutable UUID event IDs. `payloadData` is a versioned Codable local event snapshot, not a reference to mutable progress. Startup atomically converts legacy nil-payload markers from their referenced records before any sync work. Remove legacy marker snapshot/query/timestamp-ack/upsert APIs at cutover.
- New `StoredRemoteActionRecord`: generation + SHA-256 fingerprint key, original normalized podcast/enclosure/GUID/device identity, timestamp, encoded action, and waiting reason (unknown episode or active playback boundary). Persist unresolved actions before advancing a cursor. Delete a row only after a successful application/intentional dominance decision in the same transaction. Account removal deletes account-scoped inbox/outbox/domain rows, never listening or feed state.
- New `StoredSyncSubscriptionRecord`: generation/feed-ID key and nullable last-observed server membership. This is the three-way subscription baseline, not the library's subscription flag.
- New `StoredURLAliasRecord`: unique key is kind plus normalized URL (episode aliases additionally include stable feed ID), with stable target entity ID. Initialize requested/effective feed aliases and enclosure aliases. Rewrites never change `FeedID`/`EpisodeID` or lose queue/download references.
- New `StoredEpisodeNotificationRecord`: stable episode-ID key, feed ID, discovery time, and delivery state `pending/submitted/suppressed`. Create only for alert-eligible new discoveries, in the same commit that inserts the episode. These rows are local, not account-scoped or remotely synchronized.
- Publish `notificationsEnabled`, `lastFeedCheckedAt`, and `nextFeedAttemptAt` in immutable `StoredPodcast` snapshots; keep ETag and internal synchronization metadata out of the UI model.

The V6 bootstrap is idempotent and commits before the initial snapshot is published. Keep the existing legacy JSON import only as a one-way importer into the new canonical state/outbox; no new writes to legacy JSON or global credential keys. Remove per-podcast action cursor persistence from the new schema once all callers have moved to the durable inbox/global incremental stream; retain its historical declaration solely for migration.

### 2. Establish precise, server-independent listening mutations

In new `Packages/PodKnotCore/Sources/PodKnotCore/Models/ListeningState.swift` and `Rules/ListeningRules.swift`, introduce `ListeningState` and deterministic local/remote reduction. No existing type represents explicit completion or listening passes; `ProgressRules` currently only compares numeric position with duration. Reuse its finite/clamping checks and 0.95 threshold, but stop deriving durable played state solely from RSS duration.

`ListeningState: Codable, Equatable, Sendable` contains `passID: UUID`, `passStartedAt: Date?`, `position: TimeInterval` (precise resume), `furthestPosition: TimeInterval` (same-pass high-water), `isPlayed: Bool`, `completedAt: Date?`, `updatedAt: Date?`, `lastLocalSeekAt: Date?`, and `lastLocalExplicitAt: Date?` (also a new optional episode column). `StoredEpisode` exposes state, exact computed `progress == listening.position`, explicit `isPlayed`, and `controlRevision: Int64`. Duration prefers observed engine duration, then stored feed duration; a validated remote total may fill an otherwise absent duration, never replace known engine/feed data. Unknown stays nil. Shared `isListened` is `isPlayed || furthestPosition > 0`.

Replace `enqueuePlaybackState`/`setPlaybackState` and the `setPlayback` wrapper with these exact app-level operations, implemented through the existing FIFO:

```swift
struct PlaybackSessionMetadata: Equatable, Sendable {
    let queue: [EpisodeID]
    let rate: Double
    let sleepDeadline: Date?
    let sleepEndEpisode: EpisodeID?
}
struct PlaybackSessionToken: Equatable, Sendable {
    let episodeID: EpisodeID
    let sessionRevision: Int64
    let controlRevision: Int64
    let passID: UUID
}
struct PlaybackSelection: Sendable {
    let token: PlaybackSessionToken
    let position: TimeInterval
    let didReachEnd: Bool
}
enum PlaybackCheckpointReason: Sendable {
    case periodic, pause, background, switchEpisode, seek, ended
}
struct PlaybackCheckpoint: Sendable {
    let token: PlaybackSessionToken
    let position: TimeInterval
    let mediaDuration: TimeInterval?
    let occurredAt: Date
    let reason: PlaybackCheckpointReason
}
func enqueuePlaybackMetadata(_ metadata: PlaybackSessionMetadata) -> Task<Void, Error>
func selectPlaybackEpisode(_ episodeID: EpisodeID?) async throws -> PlaybackSelection?
func enqueuePlaybackCheckpoint(
    _ checkpoint: PlaybackCheckpoint,
    metadata: PlaybackSessionMetadata
) -> Task<Void, Error>
func beginListeningPass(_ episodeID: EpisodeID, at date: Date) async throws -> ListeningState
func recordMediaDuration(_ duration: TimeInterval, for episodeID: EpisodeID) async throws
```

Keep `setPlayed(_:isPlayed:) async throws`, `setQueue(_:)`, `follow(_:)`, `unfollow(feedID:)`, and download APIs as the UI-facing local commands. `setQueue` writes only device state. `setPlayed(true)` persists explicit completion even when duration is unknown; it never fabricates a total. `setPlayed(false)` explicitly starts a new pass at zero, even when numeric progress is already zero. Explicit reset/replay and explicit played changes increment `controlRevision`; stale checkpoint tokens cannot overwrite them. A rejected stale listening checkpoint may still save valid queue/rate/sleep metadata, but cannot change episode history or replace the current resume position with its stale sample. Checkpoint and matching session position commit in one transaction.

`PlaybackController.persist` splits into session-only and checkpoint paths. Rate, sleep-timer changes, queue edits, and paused startup restoration use only session persistence. Real progress uses existing 60-second checkpoint throttling plus immediate local checkpoints at pause, background, switch, successful user seek, and end; subsecond clock updates remain in memory. `handlePrepared` stores a valid observed duration without recording a listening event. Natural `.ended` marks completion even if RSS/media duration is unavailable; positive actual end position becomes the observed duration. Queue advancement uses this semantic completion, including sleep-end behavior (complete locally, keep queue paused when the timer requires it).
Only user-origin seek completion records a local seek/checkpoint. Restoration and remote-adoption seeks align engine/device state without generating local listening intent.

A fresh start of a played episode at zero—explicit row replay, queued selection/autoadvance, or Play All—durably creates a new pass first. Transport pause/resume and interruption recovery continue the current pass even when 95%-played or manually marked played; restoration never creates a pass. Actual ended state, not `isPlayed`, controls paused-end queue advancement. A local seek changes resume without erasing high-water/completion. `lastListenedAt` remains local to actual app playback.

Add `sessionRevision: Int64 = 0` and `didReachEnd: Bool = false` to the V6 playback record/snapshot. `selectPlaybackEpisode` persists only an explicit current-item transition, derives its initial position from canonical state and returns the new token; guard stale controller selection tasks with the existing request generation before enqueueing. Increment session revision on selection/current-pass replacement. Metadata-only saves cannot write current item, position, end flag or listening state. Checkpoints must match current episode/session/pass/control tokens before updating either listening or the device position. Bind the controller to the new token after an explicit/remote state change. Set `didReachEnd` only for accepted current-session `.ended`; preserve it through pause/relaunch, clear it on a new item/pass or successful seek away from end. A resume at actual end follows existing next-in-queue behavior, including a previously expired sleep-end timer; explicit row replay remains replay of that episode.
Replace Core `QueueRules.complete(_:position:duration:in:)` with `complete(_:in:)`, retaining its current-item identity guard and queue transition but removing the numeric threshold gate. Its callers are the accepted `.ended` path and `advanceFromPausedEnd` after checking `didReachEnd`; merely marking an episode played does not advance the queue. On resume after sleep-end, advance to the next playable queued item; with none, finish/idle rather than replay an ended engine item. Update all Core/app test references to the semantic contract. Remove `PlaybackController.interruptedPositions`: checkpoint the departing episode before selection and restore from its precise canonical record instead of an unfenced parallel position cache.

Add `EpisodeListeningChange` to committed database results (episode ID, origin `.checkpoint/.localExplicit/.remote`, old/new control revision and state), and `LibraryStore.onListeningStateChanged` as the controller's weakly bound callback. A reset of the current episode invalidates prior seeks/checkpoints and seeks to zero, preserving whether playback was playing or paused; ignore old time callbacks until the new seek finishes. Explicit mark-played does not force an unsolicited transport stop; later same-pass ticks cannot clear its completion. Remote higher same-pass progress does not seek a currently playing engine; paused resume adopts merged progress unless a newer local user seek takes precedence. Remote reset/restart of a playing episode is kept in the durable inbox until a playback boundary; do not discard it or upload an older-pass checkpoint over it.

Publish exact committed episode state in canonical snapshots, including 61→89 seconds within the same minute. Preserve the lightweight `ClockProjection` and library-list projection optimization; never throttle canonical values used by restoration.
Canonical resume and the running engine clock are distinct: ordinary checkpoints set episode resume to `max(existingResume, sampledPosition)`, while a successful explicit local seek may set it lower; all checkpoints retain the pass high-water. The device-session position records the actual engine sample. Thus remote 300 followed by active-engine checkpoint 240 does not undo the accepted 300, but a user seek to 120 can retain 120. Restore/source selection and paused resume use canonical episode resume (respecting the local-seek precedence), not a stale device sample; remote merge never jumps a playing engine.
Clamp live engine/device samples to validated media duration. Do not discard greater incoming remote progress merely because RSS duration is shorter; its own valid total determines remote completion. Once actual media duration is known, clamp the resumable media position to that range without clearing played state or erasing remote high-water evidence. Source preparation must not pre-clamp an accepted resume point against provisional RSS metadata before the engine supplies its real duration.

Migrate all local callers in `PlaybackController`, `UITestFixtureCatalog`, and tests using the removed persistence APIs. Align played/filter/status consumers in `HomeView`, `EpisodeDetailView`, `PodcastEpisodesView`, `QueueView`, `NowPlayingView`, `PlayerQueueView`, `DownloadsView`, `EpisodeRowPresentation`, and `RecentEpisodeRules` with explicit `isPlayed`; live row presentation may additionally preview the existing 95% threshold for the current pass. Do not change seeking's requirement for a known media duration.

### 3. Make subscription and listening reconciliation explicit

#### First connection and account replacement

Remove `GPodderInitialSyncStrategy` and the destructive “Use Server State” branch, including its settings dialog and strategy-only fixtures/tests. Connect performs one non-destructive merge. Authenticate/probe and fetch the candidate's complete subscriptions and actions before committing its account. Standard baseline: account-wide current subscription list, then device delta from zero to establish a genuine cursor; apply that delta to the snapshot. Nextcloud baseline: subscriptions/actions with `since=0`. Create remote-only subscription stubs without waiting for RSS; action application and unresolved-action inbox insertion belong to the same baseline commit.

Merge against the **current** local database at commit, including edits made during the fetch. Preserve local-only subscriptions/listening, and let explicit local unsubscribe tombstones defeat old remote membership snapshots. Record server membership separately; seed the new generation's outbox with local state not already represented remotely. Untimestamped legacy local state does not override a demonstrably newer remote reset; otherwise retain greater same-pass progress. Absence from a full response never clears local episode state.

Candidate authentication/fetch/credential/save failure leaves the old account and library intact. Serialize account operations: cancel and await the old network pump before committing replacement; fence every response commit by generation. After account commit, publish that durable identity even if another account request arrived meanwhile, then process the next request. Disconnect deletes only generation-scoped sync state and its credential, not local subscription/listening tombstones.

#### Subscription rules

Use three-way reconciliation of local membership, last-observed server membership, and incoming server change:
- Pending local follow/unfollow wins over a contrary pull. Matching server membership may satisfy that exact captured intent atomically.
- Without pending intent, adopt a genuine server membership change. An unchanged snapshot cannot resurrect a local unsubscribe tombstone.
- Listening events never follow a podcast. For an unsubscribed feed, update known episodes or retain unresolved actions; do not hydrate, notify, or subscribe it.
- Remote-only subscriptions create followed URL stubs; feed failures do not undo them.
- Coalesce unsent membership changes to the latest desired value. Acknowledging an old follow cannot clear a newer unfollow. Commit the acknowledged server membership with the acknowledgement.

The protocol has no client timestamp on subscription changes. Remove/re-add entirely between snapshots can be indistinguishable; do not pretend to reconstruct it.

#### Listening normalization and precedence

`GPodderReconciler` normalizes wire data into `ListeningEvent` values for `ListeningRules`: fingerprint identity, optional genuine event time, source device, raw action kind, **optional** position/started/total, and immutable clock/reset-eligibility evidence. Retain absence versus explicit zero in fingerprints and inbox payloads; the reducer decides progress/reset/completion against current state. Treat only legacy `-1` as absent, reject other negative/nonfinite/unsafe-integer-conversion playback values, and require positive real totals when present. Make remote `GPodderEpisodeAction.timestamp` optional; outgoing events always have their allocated timestamp.

1. Within a known pass, retain furthest progress and explicit completion. Local 240 seconds plus remote 300 becomes 300. Newly local-played plus older remote partial stays played. A newer local seek may retain its precise resume point while the synchronization high-water advances. A lower unfinished remote position is not a reset.
2. A pass starts on explicit local reset/replay, a genuinely newer remote `new`, a genuinely newer zero-position `play`, or a newer incomplete `play` after completion with `started == 0`. Remote “newer” means strictly after accepted `updatedAt`, the pass boundary, and previously observed remote pass-changing evidence. Untimestamped actions cannot reset/restart; never substitute a retrieval cursor for absent event time.
3. Advance `controlRevision` on a pass boundary. Ignore actions predating it. At equal timestamps retain existing local explicit intent; otherwise completion beats progress, greater progress beats smaller, and reset needs a strictly newer time. Sort response events oldest-first, with those precedence rules and a stable normalized fingerprint as final tie-breaker, never array order.
4. Persist a generation-scoped remote head per known episode (latest timestamp/fingerprint/action) to distinguish newly observed restart evidence from replay of an old event after a local edit. Older same-pass events may still add greater progress; they cannot create another pass. Duplicate pulls create no new outgoing event or pass.
5. Accepted dominating remote progress can retire weaker same-pass local checkpoints. A strictly newer accepted remote event after a queued reset can satisfy that barrier; a newer accepted remote pass change supersedes older-pass queued writes. Never drop an explicit completion/reset because of an older pull, and never send a queued barrier/checkpoint that would leave the server below the state just accepted.
6. Hold remote pass changes for a playing episode in the durable inbox until pause/end/switch/background checkpoint. Commit that local checkpoint first, then reconcile the pending event against the resulting state. Newer local intent can dominate it; otherwise apply and notify the controller. Do not upload an old-pass checkpoint while this decision is deferred.
7. Bare `play` is unspecified listening evidence, not portable completion. Missing/negative legacy playback fields are absent; never turn them into a duration-sized completion. Known position/total crossing 95%, or explicit local completion, sets played.

Add `lastLocalWireTimestamp: Int = 0` to episode persistence. Allocate `max(floor(occurredAt), previousLocalWireTimestamp + 1)` only when creating a real local listening event; preserve it on retry, never retimestamp at upload. Events over five minutes ahead of the response server timestamp may contribute ordinary high-water but cannot reset/restart; expose clock-skew health. Add `StoredRemoteActionHeadRecord` (generation/episode key, latest genuine event time, fingerprint, encoded action); delete it on account removal, not on ordinary acknowledgement.
Use the allocated wire time as the local event's ordering time in `updatedAt`/pass boundaries; retain original occurrence time for history. Explicit played/reset/replay also sets `lastLocalExplicitAt`; equal-time remote events cannot change that intent. For equal-time remote groups, reduce reset first, then partial progress in ascending position, then completion, with stable fingerprint tie-breaking; an equal-time reset still cannot override pre-existing state. Advance remote heads only when an action is resolved or an accepted outgoing projection is acknowledged, not when merely placing it in the deferred inbox. Seed acknowledged projection timestamps in the head so an own reset echo cannot manufacture another pass, including on Nextcloud where device metadata is lost.
Persist original `responseServerTime: Date?` with every inbox action and normalized event: valid envelope time, otherwise valid HTTP Date, never later hydration time. Classify events over five minutes ahead as ineligible to reset/restart and preserve that classification across deferral/relaunch. Without server-time evidence, accept additive high-water/completion but no remote pass change. Local explicit reset/replay remains available. This clock evidence is distinct from the retrieval cursor.

#### Durable inbox/outbox and wire projection

Replace marker-derived uploads with immutable `SyncOutboxEvent` snapshots. Use `captureSyncBatch(domain:limit:expectedGeneration:)`, revised remote commit methods, and `acknowledgeSyncBatch(batchID:rewrites:expectedGeneration:)`. Add V6 `StoredSyncBatchRecord` (UUID key, generation, domain, capture date, encoded event-ID/revision list, immutable projected HTTP body, state `captured/uncertain`) and nullable `batchID` on outbox rows. Persist capture before POST. An entity with unresolved captured work cannot enter a newer batch; unrelated episodes/domains remain eligible. Change push signatures to `pushSubscriptions(body: Data)` and `pushEpisodeActions(body: Data)` so persisted bodies are sent without re-encoding/filtering.

- Coalesce only unclaimed same-pass checkpoints; keep reset/completion barriers. Captured rows are excluded from coalescing. A process restart with an unacknowledged captured batch, or a timeout/cancellation/invalid acknowledgement after dispatch, marks it uncertain. Reconcile before retrying identical captured content or transactionally retiring that batch and re-capturing only surviving intents; never mutate its old body. A known pre-dispatch failure can release its claim. Acknowledgement validates captured IDs/revisions and never removes a later event. These guarantees prevent regression of **observed/reconciled** state, not an unobservable other-client write between GET and POST.
- Without an account, persist canonical local intent but create no generation outbox or remote timer. First connect seeds from canonical state. Queue/rate/sleep/download bookkeeping and notification settings never enter remote payloads.
- Insert unmatched remote actions before advancing cursors. RSS ingestion resolves them by feed alias plus GUID, then enclosure alias. Retain unresolved actions across restart; do not fetch unfollowed feeds to resolve them. Ignore unsupported non-listening actions without deleting local files/episodes.
- Client batch policy: at most 100 events/URLs per request, preserving per-episode order. Automatic opportunities send at most two batches per domain; explicit connect/manual sync may drain while execution allows. This is not a claimed server limit.
- Standard reset is `new`. Nextcloud reset is `play` at zero; include started/position/total only when real duration is known, otherwise omit started/total. Known completion sends position == total == actual duration and started == 0. Known partial progress sends the valid tuple using same-pass high-water.
- Unknown-duration completion works locally. Capture one bare `play` as best-effort evidence. Acknowledgement retires the batch but retains a still-current completion intent, setting a separate outbox delivery field `evidenceUploaded: Bool = false` to true and blocking as `durationUnavailable`; it does not mutate the immutable intent or declare completion synchronized. If the intent was superseded by a new pass, retire only that old ID. Real duration from RSS, AVPlayer or a validated remote total replaces the blocked intent with a complete event for the still-current pass/original intent time. Positive natural-end position supplies duration immediately. Unknown-duration **partial** progress sends its real position without started/total, not a bare completion surrogate.
- Standard action pulls omit `aggregated=true` to retain available reset transitions. Nextcloud and cbrgm still keep only one latest row per episode; no query can recover overwritten remote pass history.

### 4. Harden transport, identity, and credentials

Keep the route-level `GPodderTransport` responsibilities and `GPodderClient` actor, with the captured-body push signature changes above. Results distinguish optional retrieval cursor, event time and server-clock evidence. Remove podcast-action query/backfill APIs after detail refresh moves to RSS. Parsing/reduction stays off MainActor.

**Response acceptance**
- Subscription snapshots: validated URL arrays, existing `{url: ...}` arrays, or objects with correctly typed `add`/`remove` arrays. Deltas additionally require a valid nonnegative integral retrieval timestamp. Action envelopes require an `actions` or existing `data` array. Reject unrelated objects such as `{"error":"temporarily unavailable"}`, invalid collection types, malformed recognized fields, and nonfinite/overflow timestamps.
- A non-null error/error-list field denotes failure even if other fields resemble an acknowledgement; do not acknowledge logical errors carried in HTTP 200.
- Bare action arrays are valid history without a cursor. Never use maximum action time as a cursor. Initial/manual full pulls may merge them and mark incremental history unavailable; automatic reads then wait for powered repair while local pushes remain possible. A cursorless delta fails without advancing the old cursor.
- Standard mutation acknowledgement requires valid timestamp and correctly shaped `update_urls`; Nextcloud requires its timestamp-only object, with optional valid rewrites. Empty/HTML/unrelated/malformed responses do not acknowledge outbox rows. The client must never silently filter an event out and acknowledge the original batch.

**Cursor behavior**
- POST acknowledgement never advances GET cursors. Request `since=max(0,savedCursor-1)` and persist the actual response cursor with state/inbox commit. An incremental cursor regression preserves the old cursor and sets `needsFullRepair`. A successful validated complete baseline/full-repair transaction **rebases** that domain to its actual returned cursor, even if lower, then clears its regression condition; later deltas use the new epoch. Never silently full-pull on battery.
- Nextcloud filters by client event time while returning a server-time cursor. One-second overlap fixes boundary repeats, not delayed offline/skewed events; periodic full repair remains required.
- For Nextcloud or cursorless history, an uncertain playback send requires a complete action read/reconciliation before replay because a delta can miss a newer stored row with an older client timestamp. Mark it waiting for repair; automatic replay waits for power, while explicit Full Repair may resolve it on battery. Do not send later events for the same episode ahead of the uncertain batch. Standard retrieval-cursor servers may reconcile a delta before retry. Even full GET followed by POST has no server compare-and-swap; offline timestamps, overwritten rows and concurrent other-client writes impose a real convergence limit, not a losslessness guarantee.
- On truly device-scoped standard servers, deltas reflect the configured/synchronized device. Account-wide full subscription repair catches other-device additions; do not assume cbrgm's account-wide delta behavior applies universally.

**URL rewrites**
- In the captured-ID acknowledgement transaction, persist nonempty rewrites as aliases and update future request addresses without changing stable feed/episode IDs, queue/download references, or old aliases. Outgoing progress comes from the immutable event payload; resolve URL aliases when preparing the request.
- Empty rewritten URL means rejection: keep the event blocked with a visible domain error. Validate HTTP(S) URLs before upload to avoid cbrgm's silent invalid-scheme filtering.
- If a rewrite collides with a different existing local identity, retain both records and the affected event, report identity conflict, and do not guess a destructive merge. Other unambiguous acknowledgements may commit. Refollowing an unambiguous address can replace the blocked subscription intent.

**Account and authentication**
- `restore()` reads the durable account/credential/capabilities/health without a network probe. Replace `isConnected` with `isConfigured` plus separate health; offline launch never removes configuration.
- Extend `GPodderTransportFactory`/`GPodderClient.init` to accept persisted capabilities and seed routing without calling `detectAPI`. Persist `serverKindRaw` and `actionCursorSupported: Bool?`; remove obsolete aggregated/podcast-filter capabilities once those queries are removed. Probe only during explicit candidate connection or policy-authorized full repair. A migrated configured account with unknown kind sets repair-needed and waits for charging or explicit Full Repair, rather than covertly probing `subscriptions?since=0` on battery. Include a cold-relaunch request trace.
- Store one immutable Keychain Codable record at `account.<generation>.secret`, containing generation, normalized server base URL, username, and secret. Account stores its `credentialKey`. Stage candidate credential, commit matching account, then remove old credential. Pre-commit failure removes only the candidate; never overwrite/roll back a global secret.
- Legacy migration: copy selected global secret to scoped key, commit the account pointer, then remove globals. Recover consistently across interruption at each point. Reject scoped secrets whose embedded identity mismatches; temporarily locked Keychain means waiting for unlock, not disconnected. Pre-existing mixed legacy credentials cannot be identified reliably; authentication failure requires re-entry without losing local state.
- Extend `GPodderSecretStoring` with `keys(withPrefix:)` for only this app's `account.` Keychain namespace. Serialize startup/unlock recovery with account operations: finish any legacy pointer migration, retain the committed account's key, then remove abandoned generations. With no account, remove all scoped orphans. Post-commit deletion failure is retryable credential-cleanup health, never rollback/disconnection; enumerate again on foreground/unlock. No candidate may be staged concurrently with this sweep.
- Normalize server URLs before database/Keychain storage; reject user-info. Preserve HTTPS and DEBUG loopback HTTP rules and same-origin redirects. Never persist/log embedded credentials.
- On confirmed expired-cookie 401/login redirect, invalidate standard auth state, re-login once and replay once. Do not retry 403, failed login, arbitrary redirect, timeout or 5xx this way. Preserve parsed `Retry-After` seconds/HTTP-date on 429/503 for the scheduler.

### 5. Replace sync workers with one account-scoped pump

Retain observable `GPodderSyncService` with `restore`, `testConnection`, `connect(serverURL:username:secret:)`, `disconnect`, `syncNow` (incremental), and `repairNow` (full). The maintenance coordinator calls `exchange(request:) async -> SyncExchangeOutcome`; a request contains generation, kind, due domains and execution deadline. Coalesce with an existing pump; never create overlapping network workers.

Per due domain, pull/reconcile first, then send/acknowledge current batches. A failed subscription domain does not block playback exchange and vice versa, but do not push a failed-pull domain against unseen server state. Cursorless-history servers are the capability exception: local pushes can proceed, remote import waits for repair. RSS/local operation remain independent.

The coordinator owns execution grants (foreground, real audio, BG refresh/processing, finite UIApplication assertion), each with an ID, permitted work and deadline. Requests join the single pump under these grants, not detached Tasks. Revoke an expired grant; if another legitimate grant still permits the current work, detach only that waiter, otherwise cancel and await the actual transport task. Foreground loss revokes its grant; an explicit manual request is not itself background permission.

Use bounded round-robin request turns, check cancellation/deadline before every request, and persist `nextExchangeDomainRaw: String = "subscriptions"` on the account so successive short opportunities alternate the first domain. Perform both due pulls before bulk upload turns when time permits; one timed-out domain cannot consume an entire series of opportunities. Request timeout is at most 10 seconds for short automatic work, 20 seconds for foreground incremental work, and 60 seconds for a full-repair request, always clipped to the owning grant's remaining time. Standard authentication/probing counts against the same budget. RSS runs as an independently cancellable sibling, so a stalled sync request cannot prevent its attempt. A short opportunity may finish only some domains; leave unprocessed work due rather than reporting complete synchronization.

Persist separate domain retry/error/success state. Only a successful exchange of that domain clears its error. Overall last-synchronized time is the minimum of both domain success times and absent until both succeed; blocked completion/rejection counts remain visible. Complete full repair only after both full pulls commit; interruption leaves repair due and already-committed data intact. RSS hydration need not finish because unmatched actions are durable.

Remove the old dual request queues, 300-second playback timer, network-restoration gate, per-podcast backfill workers, implicit daily-full action-query fallback, and generic global-success clearing. Move `LibraryStore.onSyncNeeded` and playback-boundary scheduling to the maintenance coordinator, not a second timer.


### 6. Add independent hourly RSS discovery and local notifications

Under `Apps/iOS/PodKnot/Services/`, add `FeedRefreshService.swift` and `EpisodeNotificationService.swift`. Inject clock, RSS fetch closure and notification-center interface; production uses `RSSClient`/`UNUserNotificationCenter`. Neither service takes sync configuration, credentials or server health. Compose them in `AppRuntime` and inject the observable services into existing SwiftUI environment consumers.

**Discovery**
- Replace `refreshFollowedPodcasts` and sync-owned `hydrateFeeds` with `FeedRefreshService.refreshDueFeeds(reason:deadline:)` and `refresh(feedID:reason:)`. Replace database `hydrationCandidates` with `feedRefreshCandidates(now:feedIDs:force:)`, including persisted attempts, validators, and subscription state.
- Target one successful revalidation per followed feed per 60 minutes on battery **and** power, even with notifications disabled or no account. Startup/foreground catches up due work; follow/refollow and first opt-in request an immediate silent baseline. Detail entry refreshes if due; explicit pull-to-refresh can bypass freshness, never server `Retry-After`.
- Reuse conditional `RSSClient.fetch(url:validators:now:)`, response metadata and 304 handling. Add a fetch `cachePolicy` argument (default existing behavior) so scheduled discovery can explicitly revalidate rather than receive an hour-old URLSession cache hit. Preserve ETag/Last-Modified; server freshness suppresses redundant opportunities within the hour, but does not indefinitely postpone the hourly revalidation target. Honor `Retry-After`.
- Fetch at most two feeds concurrently, one in Low Power Mode. Order never-checked then oldest-successful feeds; persist attempts before work and next eligibility afterward. A valid 304 updates check time/validators and any pending silent-baseline flag, never episode data. Failures retain episodes and back off 60/120/240/... seconds, capped at one hour, extended by Retry-After.
- Commit feed metadata, new/updated episodes, matching inbox reconciliation and notification candidates atomically. Recheck `isSubscribed` at commit; a response arriving after unfollow cannot refollow or notify. Feed ingestion never overwrites listening state with RSS metadata. Preserve observed media duration when RSS reports a different duration.
- Normal refresh uses a 20-second per-request timeout and the execution deadline; cancellation leaves unprocessed feeds due for a later opportunity. No detached feed task may outlive its background execution grant.

**Per-podcast opt-in and alert baseline**
- Add `LibraryStore.setNotificationsEnabled(_:for:) async throws`; preference defaults false and survives restart/unfollow/refollow. Toggle off/unfollow suppresses pending records and cancels their pending OS requests. Refollow resets the silent baseline but retains the opt-in.
- Add “New Episode Notifications” to the existing `PodcastDetailView` More menu (`podcast.more`), accessibility ID `podcast.notifications.toggle`, only for followed feeds. On explicit enable, persist preference and query authorization. Request `.alert`/`.sound` only if `.notDetermined`; authorized/provisional/ephemeral can deliver, denied shows “Notifications blocked in iOS Settings” plus Open Settings (`podcast.notifications.openSettings`). No startup/global prompt or default-on switch; denied permission does not stop RSS.
- First ingestion after migration/follow/import/refollow/enable is silent and sets `notificationBaselineReady`. A 304 in response to stored validators also establishes the baseline, including a previously ingested **empty** feed; an unsolicited 304 without validators is not a successful baseline and requires a later unconditional fetch. Empty new feeds baseline on their first successful response. Baseline ingestion still updates episodes normally.
- Later ingestion considers only newly inserted stable GUIDs. Suppress historical expansion whose publication date is older than the previously newest dated episode; allow equal dates/new GUIDs and undated new GUIDs. Existing-GUID metadata edits never notify. Subscription, opt-in, authorization and `!episode.isListened` must all hold; recheck before delivery. Episodes seen while disabled/denied do not become a notification backlog after enable/grant.

**Delivery and navigation**
- One local notification per eligible episode, grouped by stable feed thread ID; title is podcast title and body is episode title. Request identifier is `episode.` plus SHA-256 of stable episode ID. User info carries stable feed/episode IDs only; no autoplay action.
- Drain pending rows through one serialized notification-delivery worker with per-episode in-flight ownership; overlapping launch/feed/foreground triggers coalesce. Inspect pending/delivered stable identifiers and revalidate database eligibility after each asynchronous inspection. Add only while still pending/eligible; acknowledge submitted conditionally so a suppressed row cannot become submitted again. Disable/unfollow suppresses in the database immediately and orders removal after any already-started OS add for that identifier; after add returns, recheck eligibility and remove invalid pending requests. Failed add remains pending unless suppressed. Already-delivered OS alerts cannot be recalled reliably; stable IDs and receipts close normal duplicates, not exactly-once delivery across a crash plus the user clearing an alert.
- Install `UNUserNotificationCenterDelegate` at app launch; foreground delivery uses banner/list/sound. Store one `pendingNavigation: EpisodeNotificationRoute?` in the observable notification service and bridge early cold-launch responses from the app delegate until runtime is ready. `AppShell` consumes it into its existing Home navigation path using the episode route, or podcast route if the episode is unavailable; show the existing unavailable state if neither exists. Never start playback when a notification is tapped.

### 7. Centralize energy policy and lifecycle opportunities

Under `Apps/iOS/PodKnot/Services/`, add `AppMaintenanceCoordinator.swift` and `MaintenanceEnvironment.swift`. The immutable environment snapshot records execution grant/scene, genuine audio activity, external power (`charging/full/battery/unknown`), Low Power Mode, and network satisfied/constrained/expensive state. Implement from scene/player state, `UIDevice` battery notifications, `ProcessInfo` power-state notifications and `NWPathMonitor`; inject clock/sleep and snapshots in tests. Unknown power is battery. Observe playback transport changes, not the half-second clock, and inject the coordinator through `AppRuntime`.

Use one coordinator timer for the earliest eligible RSS, remote or retry deadline while foreground or legitimately executing background audio. Stop it when suspended/audio ends. Due-but-policy-blocked work waits for the relevant environment change rather than spinning an immediate timer. Local persistence/delivery/navigation never waits for this timer or network.

| Work | Eligibility and cadence |
|---|---|
| Local listening/library/session save | Immediate local transaction; no server, power or path gate |
| Explicit follow/unfollow/played/reset, pause/end/seek/switch checkpoints | Outbox only; nothing syncs immediately. Uploads with the next scheduled exchange, stale foreground pull, background flush (within granted time) or Sync Now |
| Ordinary progress push and subscription/action delta | Every 15 minutes when due and executing; 30 minutes in Low Power Mode; same cadence on external power to avoid unnecessary churn |
| RSS discovery | Per-feed 60-minute target, including battery/LPM and no-account mode; permission-independent |
| Explicit first connection / Sync Now / Full Repair | User-triggered, allowed on battery and expensive/constrained network; still requires connectivity and respects Retry-After |
| Routine full repair | Due 24 hours after last complete repair or when `needsFullRepair`; external power only, LPM off, satisfied nonconstrained/nonexpensive network |

On network recovery, run eligible due work, not a new baseline. Remote retry is persisted exponential 60/120/240/... seconds capped at one hour, extended by Retry-After; a manual action may bypass exponential delay but not server Retry-After. Authentication failure suspends automatic remote retries until credentials change or an explicit test/retry, while RSS continues. Keychain-unlock retry is triggered by foreground/protected-data availability. Power loss cancels automatic repair at the next cancellation point, leaving repair due; it does not cancel explicit user-authorized full repair.

`AppRuntime.start` restores local player/library first, restores account without networking, then starts maintenance; do not await remote work before RSS or usable UI. Replace direct `syncStartup`, `syncForegroundIfStale`, `syncInBackground`, `syncPodcast`, and duplicate playback timers/callback scheduling with coordinator triggers. `PodcastDetailView.task` calls local feed refresh, not action-history backfill. Keep download background URLSession restoration unchanged.

In `PodKnotApp` and `project.yml`:
- Keep and repurpose existing permitted `xyz.kuvshynov.PodKnot.next.sync` as the combined short `BGAppRefreshTask`, so existing scheduled requests remain valid. It refreshes due RSS even when there is no account, and exchanges due deltas if configured.
- Add `xyz.kuvshynov.PodKnot.next.sync-repair` as `BGProcessingTask`, set `requiresExternalPower = true`, `requiresNetworkConnectivity = true`, and add `processing` alongside existing `audio/fetch`. Register both before launch finishes.
- Schedule the refresh request at the earliest eligible feed/delta/retry date; without an account, followed feeds still schedule approximately hourly. With neither feeds nor account, cancel it. Do not cancel/resubmit an unchanged pending request or keep moving its deadline forward.
- Schedule repair only when an account has repair work; recheck runtime power/path policy when launched. No battery fallback to full history.
- Short refresh has a 25-second internal work budget. On BG expiration revoke that grant and cancel/await its exclusively owned work; detach from shared work only if another legitimate grant still owns it. Complete the BG task exactly once, reschedule, and preserve committed progress. Failure/expiry of requested work is failure; no eligible work is not. Expiration cannot strand an unowned network child after completion.
- Background scene transition always calls/flushes the local playback checkpoint under the finite existing UIApplication assertion, even without an account. Optional pending push uses the remaining grant; expiry cannot cancel/erase a committed local save. Do not use fake audio, polling while suspended, or an indefinite background assertion.

The hour is an **attempt target**, not a suspended-app guarantee. iOS chooses BG refresh/processing launch times, may disable opportunities in Low Power Mode, and does not grant normal refresh after force-quit. Catch up on next allowed execution; no push server is introduced.

### 8. Complete UI/API cutover and verification

`GPodderSettingsView` shows a durable configured account even offline, separate subscription/listening errors, pending/blocked counts, last successful exchange, and repair/energy deferral. `Sync Now` means incremental; add a clearly labeled `Full Repair` with battery-data explanation. Initial connect is merge-only; failure leaves the prior account visible with a candidate-connection error rather than falsely disconnecting it. Settings' local-primary text remains true; notification controls stay per-podcast, not global.

Expose read-only last RSS check/next eligible attempt and notification permission state in the podcast detail settings surface; gPodder settings never masquerades as feed-notification health. Accessibility IDs cover the notification toggle/denial, configured-offline state, pending/blocked work and Full Repair.

Before each exported signature change, use available SourceKit/LSP references; if the server returns no results, use targeted symbol searches. Migrate all references to removed persistence APIs, initial strategy, `isConnected`, marker snapshots/acknowledgement, per-podcast action cursors, `syncPodcast`, and old lifecycle sync entry points in app, fixtures and tests. Keep no deprecated aliases/forwarders or parallel schedulers.

#### Behavioral regression coverage

Use existing `LibraryStoreIntegrationTests`, `LibraryStoreSyncTests`, `PlaybackControllerTests`, `AppRestorationIntegrationTests`, `GPodderClientTests`, `GPodderStateStoreTests`, and `GPodderSyncServiceTests`, plus new focused `ListeningRulesTests`, `FeedRefreshServiceTests`, `EpisodeNotificationServiceTests`, and `AppMaintenanceCoordinatorTests`. Reuse persistent temp stores, `ManualPlaybackEngine`, `ManualClock`/`ServiceClock`, bounded save gates, URLProtocol fixtures, and `RecordingTransport`; inject power/network/notification status without depending on actual OS wake timing.

Required assertions:
1. No account/offline: local follow/unfollow, played/reset including unknown duration, queue/rate/sleep, downloaded playback, exact resume and paused relaunch work; zero gPodder requests. RSS still runs independently when network is available.
2. Rate-only save after mark-played cannot rewind or upload progress; reset followed by stale metadata/selection/checkpoint cannot restore an old resume point. Active local 240→remote 300→engine 250 retains canonical 300 after relaunch; explicit seek to 120 retains its branch. 61→89 survives switching/reopen. Natural end records actual completion/duration/end flag; 95% pause/interruption does not skip the remainder, while unknown-duration actual end restores correct paused queue advancement.
3. Same-pass local 240/remote 300 → 300; newer local played beats older partial; lower unfinished remote progress does not rewind; newer reset/post-completion restart creates a new pass; old/equal/duplicated/skewed events cannot repeat that reset. Resume-after-local-seek and active-episode deferred merge remain correct.
4. Initial merge retains local subscriptions/listens, imports remote-only data, preserves local unsubscribe despite remote actions, and never treats missing remote history as a reset. Genuine later remote subscription changes apply only when local pending intent does not win.
5. Remote event for an unknown episode survives cursor advancement/relaunch, then applies after feed hydration. Failed RSS/save does not lose it. Unsubscribed feeds are not hydrated or re-followed by actions.
6. Outbox capture survives termination before POST/after acceptance/before acknowledgement; immutable batches and newer intents survive correctly. Reconciled state is not rewound by retry. For NC, cursor 1000 with uncertain local event time 900/position 240 and remote event time 950/position 300 defers replay until complete repair and preserves 300. Unknown-duration bare evidence acknowledgement retains its blocked completion intent until a proper tuple is acknowledged.
7. HTTP 200 error objects, empty acknowledgements, malformed arrays/timestamps and nonfinite/overflow values cannot erase subscriptions, advance cursors or clear writes. Cover bare play versus explicit zero versus started-zero replay; clock evidence survives deferred hydration. Validate standard/NC bodies, one cookie replay/no loop, Retry-After, overlap, lower full-repair cursor rebase followed by successful delta, delayed NC action recovery, and accepted/rejected/colliding rewrites.
8. Interrupt replacement before/after credential staging/account commit, then reopen: old+old or new+new, never mixed. Recovery also removes abandoned credentials after pre/post-commit and disconnect crashes, including deferred Keychain unlock. Offline restoration retains configuration; obsolete-generation responses cannot mutate the new account.
9. Inject 10-second/15-minute/30-minute/60-minute/24-hour boundaries, power/LPM/path transitions, persisted backoff, cold relaunch with persisted protocol kind, and unknown-kind migration. Prove no automatic battery full probe/pull, explicit full allowed, no-account RSS, fair short turns despite one stalled domain, and expiry with/without another valid grant. Observe state/requests, not scheduler wiring or exact OS wake timing.
10. Two feeds/one opted in: silent initial/enable/refollow baselines, one eligible new-GUID alert, no archive/metadata duplicate, disabled/denied still discovers, persisted preference and retry dedupe. Hold OS add across unfollow and overlap two drains; suppression cannot become submitted and no invalid pending alert survives. Verify notification tap routing without autoplay.
11. Open captured V1–V5 stores with V6, then reopen V6: preserve library, exact progress, queue/downloads, account/cursors and pending intent. Inject failed bootstrap/save and verify rollback, not a store reset.

Replace tests asserting old server-wins/Use Server behavior with the new consumer-visible precedence contract. Delete incidental domain/urgency wiring tests such as `testCanonicalMutationsCreateExactDomainsAndUrgencies` rather than repinning implementation details. Update existing integration UI journeys/fixtures for merge-only connect, incremental Sync Now and Full Repair; extend `GPodderTestServer` with response bodies, state-only action overwrite, versioned conditional RSS and held-response races needed by those journeys. Adjust the existing `Tests/RealServer/README.md` journey instructions alongside its changed merge/repair integration behavior.

Run after integration from the repository root (no execution during plan mode):

```sh
xcodegen generate
swift test --package-path Packages/PodKnotCore
xcodebuild test -project PodKnot.xcodeproj -scheme PodKnot \
  -destination 'platform=iOS Simulator,id=B92B83AC-5DA2-48BB-8F6C-B0056467296C' \
  -derivedDataPath .build/LocalFirstSync
```

That iPhone 18 Pro / iOS 27 simulator was available during planning; if unavailable at execution, use a booted iPhone returned by `xcrun simctl list devices available`. The scheme contains both unit and UI targets; real-server opt-in cases remain governed by their existing environment.

#### Runtime smoke evidence, beyond unit tests

- Launch the actual app with isolated DEBUG fixture state and a disposable loopback server. Deny/stop gPodder while RSS remains available; perform local played/reset/queue/downloaded playback, terminate/relaunch, and inspect the rendered state plus request ledger. Repeat with no account.
- With two fixture feeds, enable notifications on only one using the real iOS permission prompt, establish baseline, then serve a new GUID from both. Trigger due discovery through the injected clock/coordinator, observe both episode lists update and only the opted-in alert appear; replay/relaunch and confirm no duplicate. Capture simulator screenshots of the control/permission state, alert and tapped episode route.
- Exercise initial full baseline, remote-only subscription/action, 240/300 merge, played/reset/replay and pause/end upload through actual HTTP endpoints; inspect accepted payloads and persisted state. Hold a response while navigating/playing to prove no main-thread stall.
- Inject battery then external-power environment through DEBUG fixture construction (not a production bypass). Observe 15-minute-equivalent deltas and hourly-equivalent conditional RSS on battery, no routine `since=0`, then a powered repair that recovers a deliberately delayed NC action. Trigger BG handlers through Xcode launch simulation to observe cancellation/completion; do not claim exact OS scheduling from this smoke.
- Run the existing real goPodder integration against a disposable instance when its documented API-key prerequisite is available: `PODKNOT_REAL_SERVER_API_KEY='<disposable key>' python3 Tests/RealServer/run.py` (optional documented URL/destination variables). Never use/clear the user's production state or fabricate credentials. A missing key blocks only this external-server check; report that limit alongside completed real-app/local-HTTP evidence.

## Protocol and platform evidence

- [gPodder subscription contract](https://gpoddernet.readthedocs.io/en/latest/api/reference/subscriptions.html) and [episode actions contract](https://gpoddernet.readthedocs.io/en/latest/api/reference/events.html): server retrieval cursors, reset events, aggregation, rewrites and lack of pagination/pass IDs.
- [goPodder episode handler](https://raw.githubusercontent.com/cbrgm/gopodder/main/gopodder/api_episodes.go), [SQLite upsert/query](https://raw.githubusercontent.com/cbrgm/gopodder/main/gopodder/sqlcgen/queries.sql), and [subscription handler](https://raw.githubusercontent.com/cbrgm/gopodder/main/gopodder/api_subscriptions.go): one current episode row, separate modified cursor and account-wide subscriptions.
- [Nextcloud action controller](https://raw.githubusercontent.com/thrillfall/nextcloud-gpodder/master/lib/Controller/EpisodeActionController.php), [mapper](https://raw.githubusercontent.com/thrillfall/nextcloud-gpodder/master/lib/Db/EpisodeAction/EpisodeActionMapper.php), and [saver](https://raw.githubusercontent.com/thrillfall/nextcloud-gpodder/master/lib/Core/EpisodeAction/EpisodeActionSaver.php): play-only uploads, server-time envelope versus client-event-time filtering, current-row overwrite.
- [Apple earliestBeginDate](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate) is a lower bound, not an execution guarantee; [requiresExternalPower](https://developer.apple.com/documentation/backgroundtasks/bgprocessingtaskrequest/requiresexternalpower) gates processing tasks.

## Critical implementation anchors

1. `Apps/iOS/PodKnot/Persistence/LibraryDatabase.swift` — transaction ownership, canonical mutations, inbox/outbox and migration bootstrap.
2. `Apps/iOS/PodKnot/Persistence/LibraryModels.swift` and `Persistence/Schema/` — immutable projections, frozen historical schemas and V6 records.
3. `Apps/iOS/PodKnot/Playback/PlaybackController.swift` — checkpoint/session split, actual duration, pass-boundary handling.
4. `Apps/iOS/PodKnot/Sync/GPodderSyncService.swift` — account replacement, serialized exchange and per-domain health.
5. `Apps/iOS/PodKnot/App/` — runtime composition, notification delegate, energy-aware foreground/audio/BG lifecycle.

## Assumptions & contingencies
- Confirmed user choice: furthest progress wins within a listening pass; a newer identifiable reset or restart after completion starts a new pass. An unexplained lower remote position on an unfinished episode does not rewind it.
- Confirmed user choice: explicit first connection and explicit Full Repair may run on battery. Automatic full repair waits for external power.
- Confirmed user choice: balanced battery sync targets 15-minute progress/delta exchanges while iOS permits execution; explicit follow/unfollow, played/reset, pause and end actions use a short coalescing delay.
- New requirement: independent RSS freshness targets one hour on battery, with local new-episode notifications and no sync-account prerequisite. No push server is required; a suspended/force-quit app cannot promise an exact hourly delivery deadline.
- Confirmed notification choice: alerts are opt-in per podcast, default off, and gated by iOS notification permission. Request authorization only after explicit per-podcast enable; no launch prompt or global default-on switch. RSS refresh does not depend on alert preference or permission.

