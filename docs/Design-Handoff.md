# PodKnot Design Handoff

> **Design-only implementation handoff — iPhone, iOS 26+.** This document does not create an app target, project, assets, or tests. It records the current design evidence and the implementation decisions that turn it into the focused MVP in `MVP-SwiftUI-Plan.md`.

## Authority, scope, and evidence labels

- **Authority:** `PodKnot draft` → page `iOS 26 HIG – Screens` (`64D6328C-8B66-4FFB-A3CA-8956A3AD9A67`) and page `Components` (`81791F59-16F4-4DB2-83EE-37A4393CBD92`). The document probe reported Sketch **2026.3.1**, public API **2.0.0**.
- **Not authority:** every `Archive – …` page and every `Review – …` page. Do not copy their alternate screens or revive their features.
- **Observed** means a concrete Sketch layer or predecessor source was inspected. **Decision** means the MVP choice for the next builder. A Sketch frame is a visual/state reference, **not** a separate SwiftUI view requirement.
- **Scope decision:** local-first iPhone MVP: add/follow a podcast, play/resume, queue, and download. One app target only; no account, gPodder/iCloud sync, watch target, WatchConnectivity, analytics, onboarding, themes, groups, saved moments, statistics, OPML, charts, bulk download management, chapters, transcripts, enhanced-feed UI, or custom speed scrubber.

## What was inspected

### Representative screenshots

No image was exported or copied into this repository. `get_screenshot` returned the following captures inline, so Sketch emitted **no temporary filesystem path** for any of them.

| Source layer | Capture path | Observed visual findings |
|---|---|---|
| `Home` — `890004DF-78DF-435E-BB2B-0FA0F3DB3735` | Inline MCP response; no temp path emitted | Grouped gray ground, contiguous white episode rows, thin teal progress, and a floating playback/tab treatment. It also shows Groups and bespoke release cards; those are deliberately excluded below. |
| `Add Podcast / Search Results` — `498193A1-0F63-4D27-AD15-1A224B6F29F3` | Inline MCP response; no temp path emitted | Native-looking Cancel/title header, 44pt search field, result count, full-width podcast row, and a bottom “Add by RSS Link” method switch. |
| `Player / No Chapters Data` — `02AAF2FF-338C-4598-AD4B-3C0F31D7F961` | Inline MCP response; no temp path emitted | Artwork-derived pale ambient background, 264pt rounded artwork, continuous progress, and compact lower playback controls. The frame also visualizes a deferred saved-moment path; do not implement it. |

### Reusable predecessor evidence (reference, not a port)

- **Observed:** `PodKnot/PodKnot/Networking/RSSService.swift` at predecessor commit `933aba9cf68018a19f1a24fe5c8a809b5f0111f8` is an `actor` with raw-data parsing, URL sanitization, HTTP status handling, conditional validators, and cancellation-compatible `URLSession` calls. Reuse the proven RSS parsing/networking *logic* in `PodKnotCore`; do not bring account-auth, sync, or app-model dependencies across.
- **Observed:** `PodKnot/PodKnot/Views/Components/ArtworkStore.swift` is a shared actor with memory/disk lookup, in-flight coalescing, image decoding, and a deterministic fallback. Reuse that small ownership model app-side for the new `ArtworkStore`.
- **Observed:** `PodKnot/PodKnot/State/PlaybackPresentationState.swift` publishes a single immutable artwork-plus-palette revision and begins preparation on item identity change rather than on opening the player. Preserve that property in the new `PlayerProxy`/render snapshot design.

## Native surface rules

**Decision:** use the platform surfaces named in the MVP plan rather than reproducing every Sketch shape:

- `TabView` for the four top-level destinations; each tab owns its own `NavigationStack`. The mini player uses [`tabViewBottomAccessory`](https://developer.apple.com/documentation/swiftui/view/tabviewbottomaccessory(content:)). `TabView` is the SwiftUI container for interactive child tabs ([Apple](https://developer.apple.com/documentation/swiftui/tabview)); a tab bar is for top-level app sections ([HIG](https://developer.apple.com/design/human-interface-guidelines/tab-bars)).
- Use `List`, `Form`, `Section`, `NavigationLink`, `Button`, `Menu`, `Toggle`, `Picker`, `ProgressView`, `ContentUnavailableView`, sheet presentation, and `confirmationDialog` directly. `ContentUnavailableView` is specifically intended for unavailable content, including empty lists, search misses, and network errors ([Apple](https://developer.apple.com/documentation/swiftui/contentunavailableview)).
- Use `.searchable` and `.onSubmit(of: .search)` for name search; `.searchable` configures the platform search field ([Apple](https://developer.apple.com/documentation/swiftui/view/searchable(text:placement:prompt:))). Do not rebuild the Sketch field as a custom text-input component. Use the system `AVRoutePickerView` for audio routes, not a custom route menu.
- Opaque content rows/cards sit above the grouped background. The full player is artwork-derived ambient background plus native functional controls—not a Glass content surface. Restrict native glass/material to floating navigation/playback chrome; it never goes behind a text-heavy content row ([SwiftUI `glassEffect`](https://developer.apple.com/documentation/swiftui/view/glasseffect(_:in:)); [HIG: Materials](https://developer.apple.com/design/human-interface-guidelines/materials)).
- Sketch's `402 × 874` canvases and fixed text masks are references only. Use flexible rows and system spacing; do not make the app’s geometry match the canvas pixel-for-pixel.

### Visual conventions

| Concern | Decision |
|---|---|
| Color and surfaces | Light reference: grouped `#F2F2F7`, opaque white row/card surfaces, semantic system colors in dark mode. Full-width content rows form contiguous bands; inset `ContentCard`s use 18pt corners and 16pt internal padding. Never bake light colors into text/background APIs. |
| Artwork | Always rounded square, never circular or stretched. Show a deterministic placeholder while loading, unavailable, or decoding failed. The player uses a prepared image-and-palette snapshot, not a live image fetch during presentation. |
| Touch and type | Every interactive affordance is at least 44pt. Labels wrap and rows grow. Test at an accessibility Dynamic Type size; `DynamicTypeSize` exposes the accessibility sizes and lets a layout change from horizontal to vertical when needed ([Apple](https://developer.apple.com/documentation/swiftui/dynamictypesize)). |
| VoiceOver | Icon-only controls get concise labels (“Play”, not “Play button”), plus values/hints where they convey state. Apple’s `accessibilityLabel` guidance explicitly avoids repeating an existing control trait ([Apple](https://developer.apple.com/documentation/swiftui/view/accessibilitylabel(_:))). Progress exposes elapsed/duration and adjustable seeking; use a native `Slider`, whose step also supports VoiceOver adjustment ([Apple](https://developer.apple.com/documentation/swiftui/slider)). |
| Motion | With `accessibilityReduceMotion`, replace custom morphs, parallax, and large 3D-like movement with a short opacity/none transition; Apple says that preference should avoid large animations, especially simulated depth ([Apple](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducemotion)). |
| Transparency | With `accessibilityReduceTransparency`, replace glass/material backgrounds with opaque semantic surfaces; Apple says semi-transparent backgrounds should become opaque ([Apple](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducetransparency)). |

## Navigation and presentation map

```mermaid
flowchart TD
  Home[Home tab] --> Episode[Episode detail]
  Home --> Podcast[Podcast detail]
  Library[Library tab] --> Add[Add Podcast sheet]
  Library --> Podcast
  Library --> Downloads[Downloads]
  Add --> Preview[Podcast preview]
  Preview -->|Follow| Podcast
  Episode -->|Play / resume| PlayerState[PlayerProxy]
  PlayerState --> Mini[Tab bottom mini player]
  Mini --> NowPlaying[Now Playing sheet]
  NowPlaying --> QueueSheet[Shared QueueView sheet]
  UpNext[Up Next tab] --> QueueTab[Shared QueueView body]
  Settings[Settings tab] --> Downloads
```

**Decision:** preserve a tab’s navigation path while people switch tabs. Present `AddPodcastSheet` from Library. Both discovery methods converge on one preview, then Follow navigates/dismisses to `PodcastDetailView`. Present the full player from the mini player; present its queue with the same `QueueView` body as the Up Next tab. Do not put a second mini player inside that queue sheet.

## Screen and state map

The “Sketch reference” column is exhaustive for relevant current visual states. “Implement” describes one SwiftUI screen with state, not one view per listed frame.

| Screen | Sketch reference(s) | Implement: state and action | Exclude from current broad design |
|---|---|---|---|
| **HomeView** | `Home` `890004DF-78DF-435E-BB2B-0FA0F3DB3735`; paused state `57C9A701-179E-44DA-A81D-6A9E3EAA2C5A` | Continue Listening plus new episodes from followed shows using `EpisodeRow`. Tapping a row opens episode detail; its trailing action uses the shared menu. Render the accessory only when `PlayerProxy` has a current item. | Groups, group play, group cards, bespoke release cards, discovery/charts, saved moments. |
| **LibraryView** | `Library` `89BB5FA0-CD26-4B30-AA0D-1039B5FF28D6`; visual source has groups/saved moments/filter/add | Followed podcasts, local `.searchable` filtering, Add Podcast, and a Downloads link. A row opens podcast detail. Initial install is an actionable empty Library: `ContentUnavailableView` plus Add Podcast; this required MVP state has no authority frame. | Groups, saved moments, filters, manual sorting, the source frame’s group controls. |
| **AddPodcastSheet** | Name entry `401EBE95-01E2-42FD-B91D-0FBF0FF3E61E`, results `498193A1-0F63-4D27-AD15-1A224B6F29F3`, loading `475D9D1F-65E1-4E27-88D0-356CCE189EAE`, no results `8F23C495-F8B0-4C1E-B335-1913AA16AE1F`, unavailable `0D04CA27-E1EE-42B4-A574-90935F8F0022`; RSS entry `B8CA8735-2278-4EDE-BA64-D2A37F90CF9B`, ready `4216DCE2-4B8E-482B-BD69-88A26D039422`, loading `E89F81C1-D92C-463B-B3EF-AA65E4618FB4`, invalid `E2519AC0-684C-477E-8587-5EF41BA335B6`, connection error `245C6ABD-C43F-4067-B5E5-5BED6B122B6E`, preview `E9EDF56A-E394-475A-B282-E5A314586E14`, already following `A282AFDF-A796-4E95-9730-4492539FA046` | **Default:** name query → submit → result/loading/no-result/unavailable → select → feed-backed preview → follow. **Secondary:** RSS URL with URL keyboard, explicit Paste, disabled Preview until valid input, cancellable preview loading, validation/connection errors that preserve input, then the same preview. Keep query/results when returning. “Choose another” returns to the originating method. Never follow unavailable or already-followed feeds. | Separate pages per error, live API sample content, account/private-feed entry, browsing recommendations. |
| **PodcastDetailView** | `Podcast Detail` `A336BA5B-EA18-4A60-8BA2-F5F029CFD8CA`; no episode artwork `32C46611-9938-46A1-8C85-E3F6F0B1E8FD` | `PodcastHeader` with artwork/title/publisher and follow/unfollow, then episode rows. Missing episode art is a normal `EpisodeRow` composition, not a different episode screen. | Group detail, group settings, advanced filtering, custom collapsed-header behavior. |
| **EpisodeDetailView** | Baseline RSS `FC9EA61D-B18C-4C45-AB5A-F18AA82E9B59`; ordinary detail `684F46D7-9964-4477-B5AC-E96DD1759495`; description expanded `01F1F600-97EE-4425-ADC7-88D597E51B29` | Metadata, optional art, expandable show notes, external website link, Play/Resume, and shared queue/download actions. The baseline source’s “chapters/transcript aren’t available” copy may be informational only; it must not create a chapters/transcript feature or a deferred entry point. | Enhanced-feed panels, transcript, chapters, saved moments. |
| **NowPlayingView** | No-chapters reference `02AAF2FF-338C-4598-AD4B-3C0F31D7F961`; speed menu `DEB7EE02-AC64-4BA0-8CC0-1BD5F709F833`; sleep menu `7FA4FB4E-981D-4553-A6A0-FBD411CA22C4`; queue expanded `E6685328-7FC7-49AB-AB03-B8CCB97F98A6` | Artwork-derived ambient background, prepared cover/palette, title/show, continuous progress, elapsed/remaining, play/pause, −15/+30, preset-speed `Menu`, sleep-timer `Menu`, system `AVRoutePickerView`, and Queue. Native glass/material may surround functional controls only; it is not the player’s content surface. Disable seeking if duration is unknown. The current Sketch source explicitly annotates no chapters as continuous progress. | Chapters lists, saved moments, custom speed scrubber, direct playback-engine/session bindings. |
| **QueueView** (shared) | Up Next `F3B0E654-223C-4656-B585-E8867F2F910D`; player queue `E6685328-7FC7-49AB-AB03-B8CCB97F98A6`; edit state `89E01287-9ABC-4992-8AF2-69D0A293F363`; swipe refs `AAB85517-7367-4237-A1E4-90DF699B5A8B` and `855A41AC-AB99-4B84-AAA2-DE4EFF4142E8` | One body in the Up Next tab and player sheet. Current item is visibly distinguished. Support Play Next, remove, reorder, and Clear Next with a native confirmation dialog. Sketch’s inspected note `F1748FFE-B593-467B-8F3F-891F542C33BD` specifies trailing-handle reorder, row-body swipe, and VoiceOver Move Up/Move Down/Remove/Mark Played actions. | Group queue, duplicate mini player in the sheet. Undo after row gestures is illustrated by the broad Sketch note but is not an MVP requirement; do not add it just because it has a frame. |
| **DownloadsView** | Episodes `1E84260A-ECBD-4369-8000-FC41DC5731E7`; downloading/queued `E8246700-4C2F-4731-89C1-3FFA15A2524A`; failed retry `211F09BB-42D3-4C47-8BA0-425CE3253428`; empty `EEED2348-4BEF-4915-85B8-AB91D3133975`; storage full `B9E7DA86-00D8-473B-89ED-88FB128E6E79`; remove confirmation `BD896791-A32F-45E8-9082-190F04E8B408` | Offline episode rows, fraction/progress, cancel/retry/remove, basic storage summary, empty state, and actionable storage-full recovery. Each row action must describe why it is unavailable; never leave a dead control. | Separate manage/bulk screen, policies, auto-cleanup, analytics storage breakdown. |
| **SettingsView** | `Settings` `AF09A342-46AC-474C-B9B0-BF1509423DA9` | Native grouped `Form`: playback defaults, Downloads navigation, privacy/about. Reuse grouped/form semantics, not the visual source’s custom dock. | Themes, usage sharing/analytics, local/iCloud configuration, gPodder setup, listening statistics, group defaults. |

### Discovery data contract

**Decision:** name search uses the public [iTunes Search API](https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/iTuneSearchAPI/Searching.html) with URL-encoded query, country, `media=podcast`, `entity=podcast`, and a bounded `limit`. The API documents podcast media/entity values and a 1–200 limit. Map only `collectionName`, `artistName`, `artworkUrl600`, and `feedUrl` into the directory row; fetch the RSS feed before preview/follow. A service/network failure is not a zero-result response.

## Shared component map

These are implementations of the ten MVP component families, not a component framework. Use the native primitives inside each family.

| Component | Current source layer(s) | MVP behavior |
|---|---|---|
| `AppShell` | `PodKnot / Bottom Navigation / Home` `E5FD7876-E578-4168-A472-9A4BAA79654E`, Library `8D5DE1A6-4082-42A6-84FF-3E473B6680E6`, Up Next `68882EC8-A0F1-4672-90BB-767439FF861B`, Settings `3C566D62-1028-4D47-A35E-97140B271D43` | One `TabView`, four native tabs, a `NavigationStack` per tab, and one bottom accessory. It owns presentation routing only, not playback state. |
| `ArtworkView` | Placeholder `2D660537-CBB2-46AC-89D3-BB012C57E4EC`, row artwork `50891A79-E5D5-4A40-912C-EC9469781D92`, large art `27AD3E62-DADB-4572-8787-5B6F0767C1FA` | Rounded square at row/header/player size; loading/error/missing fallback; aspect-fill without distortion. |
| `PodcastRow` | `PodKnot / Podcast Row` `7F285EA9-5E78-476C-81DD-6D22A7E4A97A`; state catalog `7E3020DB-DBB4-4DC4-BB30-9DC94C1C67A3` | Artwork, title, publisher/secondary text, optional new-episode indicator, and native disclosure/action. Shared by Library, search result, and preview. |
| `EpisodeRow` | `PodKnot V2 / Episode Row` `8378CAD0-AA23-4236-A63D-369274BD92AC`; no-art `E5C13158-CDA2-45FF-AA29-6B1BD60148EC`; edge-to-edge `FE9D6ECB-2FD4-40E9-B228-5162B17F69E1` | Optional art, title, metadata, progress, playback indicator, and trailing shared action. The inspected source shows a 56pt cover, separate row-open/action hit areas, and a thin progress stripe; the runtime target stays flexible and 44pt+ for interaction. |
| `PodcastHeader` | Expanded `118C7999-C0DA-4730-9EF0-D910773E942C`; collapsed `6DA4AC79-1199-41DC-9B6F-15F2477352A3` | Show identity and Follow/Unfollow in detail and preview. Use a normal adaptive header; collapsed ScrollView art direction is not a second feature. |
| `EpisodeActionsMenu` | `PodKnot / Episode Actions` `E34EE3E6-B779-4E1A-B8A0-711E0F66913A` | Native `Menu`/swipe actions: Play Next/Add to Queue, Download/Remove Download, Mark Played/Unplayed, Share. Suppress/inactivate actions only when their real capability/status requires it. |
| `MiniPlayer` | `PodKnot V2 / Playback Dock / Compact / Home` `DADF206B-8C4E-4697-BDD7-F05AE1E18BAD`; original accessory `2A2BEEF9-FA1C-43B0-BA4A-53A37CD20346` | Current art/title, progress, play/pause, open full player. Hidden with no current episode. It is the one app-wide accessory, never duplicated in QueueView. |
| `PlaybackControls` | `PodKnot V2 / Player Controls` `EB3B2674-84ED-4469-98D3-ACD0101BCE60`; glass reference `8677BD44-5041-44E4-B986-C360C6E38CA9` | Play/pause and skip controls issue `PlayerProxy` commands. Use a small native glass/material container only in player chrome; do not duplicate state or animate a live playback host. |
| `PlaybackProgressView` | `PodKnot / Episode Progress Seek Bar` `B8A2DC90-9474-4127-A954-53B90EA28C5B` | Native `Slider`, elapsed and remaining labels, adjustable accessibility value, disabled if duration is unknown. |
| `ContentCard` | `PodKnot / Content / Info Card` `4D7F1CB8-82B2-4C2B-86C7-A564131048F2`; baseline episode card `47D81451-6ABD-4D79-B1C2-51BE978C865E` | Opaque inset card for show notes, storage summary, and information. It is not a generic glass-card system. |

### Episode row status composition

Do not encode state as mutually exclusive “variant views.” Compose these independent axes in one `EpisodeRow`:

| Axis | Values and visible consequence |
|---|---|
| Artwork | Episode art, show-art fallback, or placeholder; independent of every other status. |
| Listening | Unplayed, in progress (fraction/progress), played. Playback may be buffering, playing, paused, or failed. |
| Queue | Not queued, queued, current. Current gets the playback indicator; queued remains meaningful even when download/listening status changes. |
| Download | Not downloaded, downloading (fraction/cancel), downloaded, failed (retry), storage blocked, offline unavailable. |
| Action capability | Play/Resume, queue, download/remove, mark played/unplayed, share; derive it from the axes and reachability, not a named Sketch variant. |

The current Components page provides visual evidence for playing `8656B301-AAED-4497-8984-AE2E43CDD2DD`, queued `E9CCF87B-9AA5-4E2F-99D3-9D28A7E320C6`, downloading `DE7C879F-6112-4CE8-85EE-0DA3C2574A27`, downloaded `BC5CA047-3FB3-4E1B-ADEE-5ECFE6634942`, failed `E758753A-8633-4609-96D0-CEACAFE304A2`, and storage blocked `1790BB36-5BEA-4A22-BF60-6CE03E7D0507`. Those are visual catalog entries, not separate screens.

## Player boundary and safe mini/full transition

**Decision:** UI observes and commands **only** `@MainActor @Observable PlayerProxy`.

1. `PlaybackController` remains the one transport/current-item/queue authority and calls the app-side `AVPlayerPlaybackEngine`. It does not expose a session/engine protocol to SwiftUI views.
2. `PlayerProxy` projects controller state into UI-ready title, artwork key, progress, duration, playback state, speed, sleep state, and queue summary; command methods delegate once to the controller. `MiniPlayer`, `NowPlayingView`, rows, and QueueView never bind directly to `AVPlayer`, `AVPlayerPlaybackEngine`, a session, or an engine protocol.
3. `ArtworkStore` loads/decodes once and prepares a complete image-plus-palette display snapshot. It is replaced atomically only when the current item/art key still matches. A missing/failing image leaves the deterministic fallback rather than causing a redraw loop.
4. Opening the player only reads the already-prepared `PlayerProxy` projection. It must not begin artwork fetch/decode, palette derivation, queue mutation, or transport work on open.
5. If a custom mini↔full visual transition is used, make a **frozen rendering proxy** from that prepared snapshot and animate that inert rendering only. Hide/show the normal SwiftUI chrome around it, then dispose it after the transition. It has no playback bindings, no command methods, and no ownership of current item/progress—therefore it cannot become a second state authority. With Reduce Motion, skip the morph.

This deliberately keeps the useful predecessor snapshot behavior while avoiding the laggy direct engine/session binding that this MVP rejects.

## Designed versus required-but-not-designed states

| State | Status | MVP handling |
|---|---|---|
| Initial empty Library | Required, no current authority frame | `ContentUnavailableView`, short explanation, Add Podcast primary action; no onboarding. |
| Empty Queue | Required; no dedicated current frame identified | Explain that future play-next actions will appear; retain the Up Next tab and no duplicate mini player. |
| Empty Downloads | Designed `EEED2348-4BEF-4915-85B8-AB91D3133975` | Native empty view with an actionable path back to episodes. |
| Directory no results/network unavailable | Designed `8F23C495-F8B0-4C1E-B335-1913AA16AE1F` / `0D04CA27-E1EE-42B4-A574-90935F8F0022` | Different wording and recovery: no-result changes query; unavailable retries while preserving query. |
| RSS invalid/connection failure/already following | Designed `E2519AC0-684C-477E-8587-5EF41BA335B6`, `245C6ABD-C43F-4067-B5E5-5BED6B122B6E`, `A282AFDF-A796-4E95-9730-4492539FA046` | Preserve RSS input, Retry/choose another as applicable; never follow duplicate/unavailable feed. |
| Missing art, buffering, playback failure, unknown duration | Required; only partial visual catalog evidence | Deterministic placeholder; truthful playback/error text; unknown duration disables seeking. |
| Failed download/storage full/offline unavailable | Designed download failures/storage frame plus required recovery behavior | Retry/cancel/remove where valid; explain storage/offline constraint and offer usable recovery. |
| Clear Queue confirmation | Required by MVP, no confirmation frame identified | Native `confirmationDialog`; only clear upcoming items, not current episode/history/download. |
| Dynamic Type, VoiceOver, Reduce Motion/Transparency, dark mode | Required, not fixed Sketch variants | Use the conventions above; never add a fixed-size alternative frame. |

## Proposed deterministic UI-test fixture and accessibility contract

These are **planned** tests and launch states, not existing tests and not a claim that any command has run. Use local deterministic fixture data—never live directory/RSS network data—for UI tests.

### Launch contract

All fixture control is environment-only: the UI-test helper sets `XCUIApplication.launchEnvironment` for the actual app process. It has one form for a fresh seed:

```swift
app.launchEnvironment = [
  "PODKNOT_UI_TESTING": "1",
  "PODKNOT_RESET_STATE": "1",
  "PODKNOT_SCENARIO": scenario,
]
```

For a persistence relaunch, omit `PODKNOT_RESET_STATE` and retain only `PODKNOT_UI_TESTING=1` and the named `PODKNOT_SCENARIO`. There are no legacy launch-argument or alternate fixture aliases. Fixture controls are DEBUG-only, enter through the real store/controller/proxy composition, and are absent from Release builds.

| Scenario | Fixed state / intended use |
|---|---|
| `emptyLibrary` | No follows, current item, queue, or downloads; Library selected for the actionable first-run state. |
| `populated` | Field Atlas followed; `What the forest remembers`; known art; in-progress/played/new rows; nonempty upcoming queue; fixed storage summary. |
| `playerPaused` | Field Atlas / `What the forest remembers`, prepared cover/palette, paused duration `1979`, position `768`, and nonempty queue. |
| `directorySearch` | `Field Atlas` yields one previewable directory result. |
| `searchNoResults` | Directory query returns no results, not a service failure. |
| `directoryFailure` | Directory failure remains retryable with the query preserved. |
| `rssFailure` | RSS validation/connection failure preserves entered RSS text and recovery. |
| `alreadyFollowing` | Preview identity is already followed and cannot create a duplicate. |
| `downloadFailure` | A failed download exposes retry. |
| `storageFull` | Storage-blocked download has an actionable recovery explanation. |
| `offlineDownloaded` | Network unavailable, but the local downloaded episode remains playable. |
| `offlineUnavailable` | Network unavailable and no local episode is falsely playable. |
| `buffering` | Player projection visibly communicates buffering. |
| `playbackFailure` | Player projection exposes an actionable playback recovery. |
| `unknownDuration` | Player projection disables seeking with truthful duration state. |
| `missingArtwork` | Shared deterministic artwork fallback is visible. |

Stable accessibility identifiers are for automation only; user-facing labels and values remain localized and separate.

| Surface | Identifier / assertion |
|---|---|
| Add entry and result | `library.addPodcast`, `directory.search`, `directory.result.atlas`, `podcast.follow`. Assert the result’s accessible label includes “Field Atlas” and publisher, then assert Follow becomes Unfollow after activation. |
| Player (canonical) | `player.mini`, `player.nowPlaying`, `player.progress`, `player.playPause`, `player.skipBackward`, `player.skipForward`, `player.queue`. Assert `player.progress` is adjustable and exposes the fixed elapsed/duration value; do not assert a proxy/engine implementation detail. |
| Queue | `queue.list`, `queue.clear`. Rows expose custom actions Move Up, Move Down, Remove from Queue, and Mark as Played where valid. |
| Downloads/settings | `downloads.list`, `downloads.retry`, `settings.root`. Retry is hittable in failure fixture; settings omits sync/theme/statistics controls. |

### Per-screen focused UI gates

Simulator execution is currently unavailable because of the known CoreSimulator mismatch documented in the [Implementation Plan simulator prerequisite](Implementation-Plan.md#simulator-prerequisite). Follow that prerequisite to discover `SIMULATOR_UDID` and export `DESTINATION="platform=iOS Simulator,id=$SIMULATOR_UDID"` before running any command. The following planned commands intentionally use that discovered `$DESTINATION`; none has run.

| Screen | Deterministic launch / navigation | Behavior and accessibility assertion(s) | Visual expectation | Exact focused command |
|---|---|---|---|---|
| Home | Fresh `populated`; select Home. | `Continue Listening` and new followed-show episodes reflect the snapshot; opening a Home row opens detail, and only explicit Play changes current/`player.mini`. | **Home populated:** continuation, thin progress, native tab selection, and mini player; no groups/release cards. | `xcodebuild -project PodKnot.xcodeproj -scheme PodKnot -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO -only-testing:PodKnotUITests/HomeUITests/testContinueListeningAndNewEpisodesReflectSnapshot test` |
| Library | Fresh `populated`; select Library. | Local search filters follows without a directory request; Downloads opens `downloads.list`. | **Library populated:** followed rows, local search, Add Podcast, and Downloads link. | `xcodebuild -project PodKnot.xcodeproj -scheme PodKnot -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO -only-testing:PodKnotUITests/LibraryUITests/testLocalSearchAndDownloadsLink test` |
| Add Podcast | Fresh `directorySearch`; Library → `library.addPodcast`. Exercise `searchNoResults`, `directoryFailure`, `rssFailure`, and `alreadyFollowing` as named states. | `directory.search` submits the Field Atlas result; `directory.result.atlas` exposes title/publisher; `podcast.follow` cannot duplicate a follow; error input/query remains recoverable. | **Add Podcast results:** Field Atlas search/result, count, and RSS method switch; no live-network timing artifact. | `xcodebuild -project PodKnot.xcodeproj -scheme PodKnot -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO -only-testing:PodKnotUITests/AddPodcastUITests/testNameSearchPreviewAndFollow test` |
| Podcast detail | Fresh `populated` or `missingArtwork`; Library → podcast row. | Header title/publisher/follow state is meaningful; follow/unfollow updates Library; a missing episode image retains a standard placeholder and hit target. | **Podcast fallback:** identity header and episode list with the normal placeholder, not a blank art gap. | `xcodebuild -project PodKnot.xcodeproj -scheme PodKnot -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO -only-testing:PodKnotUITests/PodcastDetailUITests/testPodcastDetailShowsEpisodesWithoutEpisodeArtwork test` |
| Episode detail | Fresh `populated`; Home or Podcast row → episode detail. | Show notes expand; website, Play/Resume, queue, download, mark, and share actions visibly change their consumer state. | **Episode detail:** metadata, optional art, baseline actions, and no chapters/transcript entry point. | `xcodebuild -project PodKnot.xcodeproj -scheme PodKnot -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO -only-testing:PodKnotUITests/EpisodeDetailUITests/testBaselineEpisodeDetailActions test` |
| Now Playing | Fresh `playerPaused`; open `player.mini`. Also inspect `buffering`, `playbackFailure`, and `unknownDuration`. | `player.nowPlaying`, `player.playPause`, both skip controls, `player.queue`, and adjustable `player.progress` exist; unknown duration disables seeking and failure has recovery. | **Player no-chapters:** prepared Field Atlas ambient art, `12:48 / -20:11`, controls, and no chapter/saved-moment UI or Glass content surface. | `xcodebuild -project PodKnot.xcodeproj -scheme PodKnot -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO -only-testing:PodKnotUITests/PlayerUITests/testPausedFixtureRestoresClampedPositionWithoutAutoplay test` |
| Queue | Fresh `populated`; open Up Next and `player.queue`. | Both presentations expose `queue.list`, visibly distinguish current, support move/remove/play-next, and require confirmation from `queue.clear`; valid rows expose VoiceOver custom actions. | **Queue:** one body in tab/sheet, current marker, no duplicate mini player. | `xcodebuild -project PodKnot.xcodeproj -scheme PodKnot -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO -only-testing:PodKnotUITests/QueueUITests/testQueueBodyReordersAndClearRequiresConfirmation test` |
| Downloads | Fresh `downloadFailure` and `storageFull`; Library/Settings → Downloads. Exercise `offlineDownloaded` and `offlineUnavailable`. | `downloads.list` shows state/progress; `downloads.retry` is hittable after failure; storage/offline states explain recovery or local availability. | **Downloads recovery:** rows, storage summary, retry/recovery, and no unusable dead action. | `xcodebuild -project PodKnot.xcodeproj -scheme PodKnot -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO -only-testing:PodKnotUITests/DownloadsUITests/testDownloadsRetryAndStorageRecovery test` |
| Settings | Fresh `populated`; select Settings. | `settings.root` has playback defaults, Downloads, privacy/about only; it omits sync, themes, statistics, groups, watch, and account settings. | **Settings MVP:** native grouped Form without the source’s bespoke dock/deferred entry points. | `xcodebuild -project PodKnot.xcodeproj -scheme PodKnot -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO -only-testing:PodKnotUITests/SettingsUITests/testSettingsContainsOnlyMVPSections test` |

Every row attaches and reviews its named full-screen screenshot at normal/light appearance. For every changed layout, also capture and inspect dark mode and the largest supported Dynamic Type layout; those accessibility/appearance gates are not limited to three images.

### Source captures versus implementation screenshots

The three representative source captures above remain observed Sketch evidence only: **Home**, **Add Podcast / Search Results**, and **Player / No Chapters Data** were inline MCP captures with no repository asset or temporary path. They are separate from the nine all-screen implementation screenshots required by the table above and must not substitute for them.

## Future boundary

**Decision:** a future watch app may import `PodKnotCore` for value models, RSS/directory networking, and pure queue/progress rules, but it will own its UI, device storage, and platform playback. Do not create a watch target, WatchConnectivity types, account settings, shared SwiftData container, or gPodder setup in this MVP.

## Official references consulted

- [SwiftUI `TabView`](https://developer.apple.com/documentation/swiftui/tabview)
- [HIG: Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars)
- [SwiftUI `tabViewBottomAccessory`](https://developer.apple.com/documentation/swiftui/view/tabviewbottomaccessory(content:))
- [SwiftUI `.searchable`](https://developer.apple.com/documentation/swiftui/view/searchable(text:placement:prompt:))
- [iTunes Search API: Constructing Searches](https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/iTuneSearchAPI/Searching.html)
- [SwiftUI `ContentUnavailableView`](https://developer.apple.com/documentation/swiftui/contentunavailableview)
- [SwiftUI `glassEffect`](https://developer.apple.com/documentation/swiftui/view/glasseffect(_:in:))
- [HIG: Materials](https://developer.apple.com/design/human-interface-guidelines/materials)
- [SwiftUI `DynamicTypeSize`](https://developer.apple.com/documentation/swiftui/dynamictypesize)
- [SwiftUI Reduce Motion](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducemotion)
- [SwiftUI Reduce Transparency](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducetransparency)
- [SwiftUI `Slider`](https://developer.apple.com/documentation/swiftui/slider)
- [SwiftUI accessibility labels](https://developer.apple.com/documentation/swiftui/view/accessibilitylabel(_:))
- [HIG: Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)
