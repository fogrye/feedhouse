# Reviewing a change

`CLAUDE.md` says what must pass before a commit; this file says how to find the bugs that pass it anyway. It was built from the bugs that got through: every gate below points at commits it would have caught. Rules for *how* to write code stay in `ARCHITECTURE.md`.

## What got through

Of 113 commits, 47 are `fix`/`perf`. 16 of them added no test anywhere.

| Class | # | Commits (examples) | Why lint + unit + UI smoke missed it | Gate |
|---|---|---|---|---|
| Gesture and interaction | 11 | `8db094d` drag-to-reorder, `5b9460b` row menus jumping, `c48905d` speed-dial drag closed player, `8ca5235` dock controls dead, `bf40e6e` keyboard pushed dock, `ca7a3a8` late search bar, `2f41d50`/`378b42b` tab reselect, `ccacc84` morph misaligned, `f3bea3b` chapter snap | UI tests assert an element exists; nobody held, dragged, swiped or typed on the changed screen | G2 |
| Redraws, freezes, memory at scale | 11 | `9108f84`/`2a9a962` clock ticks rebuild screens, `1625ffd` rebuild per scroll frame, `b7bd47a` re-measure per frame, `a337962` History freeze, `127651f` follow toggle freeze, `dc39949` memory | Fixtures hold tens of episodes, the real library thousands; simulator Debug timings hide it | G4 |
| Visual drift | 10 | `ed4e987`/`c9cdbbd` AirPlay icon, `748fa53` theme, `fa7be23` symbol transitions, `2acfb32` chapter prefixes, `b4214ed` artwork fallback, `ccd72d0` buffering state | Nobody looked at the screen next to the design | G2 |
| Background, lifecycle, sync semantics | 7 | `ac5a990` echoed server history, `a0f86fe` consumed BG requests, `9671c56` BG launch off main, `89f1754` stale grants stall refresh, `8f154ed` inactive scenes, `d70bad1` immediate sync, `7319602` unpaired watch | Simulator UI tests never background, kill, or get a BG task; no real server or watch | G5, G6, G7 |
| Real-world feed data | 5 | `0bbee05` plain author tags, `6d58f07` missing pubDates, `c65adef` GUID change, `8542bee`, `e7066c8` chapter start on real streams | Fixtures are hand-written XML | G8 |
| Rule combinations | 3 | `a9a924a` queued in Continue Listening, `70f97f6` interrupted episode lost, `a228f90` catch-up | Tests check one action; bugs need a sequence | G3 |

A gate with no row here gets cut. A new escape gets a row, and either an existing gate that should have caught it or a new one.

## Gates

Each gate is marked **exists** (run it as written) or **to build** (a plan: until it's built, do the manual part and report the rest as not run).

| Gate | Status |
|---|---|
| G1 automated checks | exists; fails on runtime warnings in unit runs; `--checks tsan` runs the unit tests under Thread Sanitizer |
| G2 drive what changed | exists (manual, simulator tool) |
| G3 action-sequence test | exists (`LibraryActionSequenceTests`, 20 seeds × 60 steps in every unit run; its three bugs are fixed) |
| G4 scale and Instruments | exists on the phone: `RealLibraryPerformanceUITests` (Release QA, real library) and `device.py trace`/`report`; budgets read by eye; the podcast episode-list scroll isn't reached yet |
| G5 lifecycle on device | manual checklist; QA build installed |
| G6 unified log | exists; read live in the simulator and from a collected archive of the phone |
| G7 real server | passes on the simulator (local goPodder) and on the phone (same goPodder over Tailscale HTTPS) |
| G8 real feeds probe | exists (`ZZRealFeedsProbe`, opt-in) |
| G9 accessibility and appearance | exists for light mode (`AccessibilityAuditUITests`, report only); dark needs `xcrun simctl ui <udid> appearance dark` before the run |

**On the phone, use the QA build** (`scripts/device.py`, bundle ID `xyz.kuvshynov.FeedHouse.qa`): it has its own container, settings and keychain, so fixtures and experiments can't touch the listener's app (`xyz.kuvshynov.FeedHouse`). Anything that writes to the listener's app (installing over it, UI tests against it) needs a container backup (`xcrun devicectl device copy from --device <id> --domain-type appDataContainer --domain-identifier xyz.kuvshynov.FeedHouse --source / --destination artifacts/iphone-dump-<stamp>`) and the user's go-ahead first. Fixture launches reset real settings (see Device setup).

### G1 · Automated checks (every change)

```sh
python3 scripts/validate.py --changed
```

Picks lint, core, unit and the scoped UI classes from the diff. Plus `CLAUDE.md`'s rules. Necessary, not sufficient: everything in the table above passed it.

- **Runtime warnings fail the unit run.** Main Thread Checker and other runtime issues raised inside the app process during unit tests land in the result bundle; `validate.py` fails on any located in this repository's code and prints the rest (system-only ones, like CFNetwork's priority inversion behind stub URL protocols). UI tests run the app out of process, so their runtime issues are *not* collected: watch the console when driving the app (G2).
- **`--checks tsan`** reruns the unit tests under Thread Sanitizer in its own derived data. Run it for any change to concurrency (tasks, actors, delegates, `nonisolated`).

### G2 · Drive what changed (any change a person can see or touch)

1. **Map the diff to features** with the inventory below. A shared component (`Shared/Components`, `EpisodeRow`, `PlaybackDock`, `PlayerProxy`, `PlaybackProjections`) touches every feature that uses it — grep its call sites.
2. **Drive every interaction listed for those features** in the running app: simulator through the iOS Simulator tool (tap, swipe, long-press, drag, type, screenshot), in each state that applies — empty, populated, large (`--feedhouse-many-episodes`, `--feedhouse-history-stress`), playing, buffering, offline.
3. **Compare screenshots with the design** in Sketch (*FeedHouse Design System*), light and dark, default and XXXL text. (Not yet tried through the Sketch tools; the first review that does confirms it works or replaces this step.)
4. **Say what was driven and what wasn't.** "Built and tests pass" is not a review result.

Refactors that "only move code" get the full G2 for every feature they touch — `8db094d` was a refactor.

### G3 · Action-sequence test (persistence, playback, queue, listening rules)

`LibraryActionSequenceTests` drives the real on-disk `LibraryStore`, `PlaybackController` and `PlayerProxy` (with `ManualPlaybackEngine` and a manual clock) through seeded random sequences of the app's own entry points: play from a row, transcript or Up Next, pause, seek, skip, headphones' next episode, speed, reach the end, sleep at end of episode, mark played/unplayed, add / play next / remove / move / clear Up Next, follow/unfollow, feed refreshes that add, drop, redate or re-GUID episodes, remote gPodder plays, Watch updates, downloads, groups and the Up Next plan (create a group, change its settings — episode order, rotation, played episodes, filters including Per podcast —, Everything Else settings, catch-up from a podcast or an episode, toggle a group in the plan, play a group now, stop or play everything else after the plan, clear the plan), and relaunch after a background save or a kill. After every step it checks:

- `[rebuild]` the patched snapshot, list projection and every episode equal a second store reopened from disk
- `[queue]` Up Next has no duplicates, never holds the current episode, and player and store agree
- `[home]` Continue Listening, New Releases, new counts and catch-up agree with the rules computed from the whole library
- `[progress]` positions stay within 0…duration
- `[interrupted]` / `[resume]` an unfinished interrupted episode started from Up Next goes back where it came from (the listener's to the top, or the head with a plan; an automatic one back into the plan group that claims it, leading it, or leading Everything else; a catch-up's as the row), one picked from elsewhere leaves, and it resumes where it stopped, unless a remote restart held back while it played started it over
- `[playing]` the plan records the playing episode as started from Up Next exactly when it was
- `[sources]` after every action and reconcile, every automatic entry is wanted by a source and every new episode a source wants (and the listener didn't remove) is queued
- `[catchup]` a catch-up starts where the unlistened run starts, and its row is the oldest unplayed episode since then
- `[relaunch]` current episode, queue order and position survive (exact after a background save, ±120 s after a kill)
- `[plan]` with a plan, the stored Up Next is exactly its plan order: the episodes placed next, then each plan group's section, then the rest

A failure prints the seed, step, invariant, the action list and a shrunk minimal sequence. Default: 20 seeds × 60 steps (~20 s) in every unit run. More: `TEST_RUNNER_FEEDHOUSE_SEQUENCE_SEEDS=500`, `TEST_RUNNER_FEEDHOUSE_SEQUENCE_STEPS=100`, or one seed with `TEST_RUNNER_FEEDHOUSE_SEQUENCE_SEED=17`. Add an action here when a new write path or player entry point appears.

First runs (31,200+ steps) found three bugs, fixed in `9d6abf1` and kept as regression tests: Up Next saved with nothing playing showed empty after relaunch; a played-but-scrubbed-back episode interrupted from Up Next was dropped from Up Next; an interrupted episode resumed from Up Next relaunched at its stored progress instead of where it played.

### G4 · Scale, redraws, Instruments (lists, playback-adjacent views, persistence)

- **Build and data:** `scripts/device.py build --release`, then `scripts/device.py seed-library` (copies the listener's store into QA, read-only on the listener's app). Real scale, no risk to the listener's app. Debug and simulator timings mislead. Release excludes `UITestFixtureCatalog.swift`, so the stress fixtures and the XCUITest fixture harness don't exist in this build: drive the scenario by hand, or later by a UI test written without fixtures. The copied library never leaves `.build/` and `artifacts/` (both git-ignored).
- **Automated:** `scripts/device.py test --release RealLibraryPerformanceUITests` drives Release QA on the seeded library with XCTest's own metrics: cold launch (`XCTApplicationLaunchMetric`), scroll hitches on Library, a podcast's full episode list and History (`scrollDecelerationMetric`), and memory across that journey, 3 iterations each. Nobody has to hold the phone.
- **Traces:** `scripts/device.py trace SwiftUI 150` launches QA under Instruments (phone on a cable) and prints hangs, hitches and SwiftUI updates per FeedHouse view; `scripts/device.py report <trace>` re-reads one. It exits 1 on any hang of 250 ms or more. Someone has to use the app during the recording; check the report's CPU activity before trusting an empty result.
- **Disk:** an App Launch or System Trace recording writes gigabytes to `$TMPDIR` while it saves (a 15 s launch trace filled the last 16 GB of this Mac). Keep 20 GB free and record launches for 5–8 s.
- **Budgets:** no hang of 250 ms or more; scroll hitch time under 5 ms/s; first frame within about 400 ms on the real library; zero FeedHouse view updates per second behind the player while idle playback ticks; memory flat across iterations.
- **First real-library results (iPhone 16 Pro, 3 iterations):** cold launch to a responsive first frame 0.36 s average (0.41, 0.41, 0.26: at the budget); peak memory 89 MB, steady across iterations; History scrolls at 85 fps with no hitches; Library at 99 fps with one 8 ms hitch in two of three runs (3.4 ms/s average, 5.6 at worst: at the budget). The launch trace showed 0 hangs and one 63 ms hitch at 1.7 s ("potentially expensive app update"). Not yet measured: a podcast's full episode list (Library rows now carry `library.podcast.<title>`, which the test opens; it hasn't been run on the phone since).
- **Redraws:** the SwiftUI updates `device.py report` prints per FeedHouse view; for a single view, a temporary `Self._printChanges()` while playing and while editing the library (Debug, simulator, fixtures are fine for counts).

### G5 · Lifecycle on the device (playback, sync, downloads, maintenance, background)

On the iPhone with the QA build, reading the unified log (G6) and `scripts/device.py pull` (Diagnostics list, crash reports):

- background → foreground; swipe-kill → relaunch; reboot → relaunch (restoration, checkpoints)
- BG tasks on demand: pause in lldb, then `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"xyz.kuvshynov.FeedHouse.qa.sync"]` (also `.sync-repair`, `.transcribe`)
- audio: lock screen and Control Center controls, AirPods in/out, AirPlay, phone call or Siri interruption, another app taking audio, sleep timer across lock
- network: airplane mode mid-stream and mid-download, Wi-Fi ↔ cellular, Low Power Mode, storage full
- watch: paired, phone reachable/unreachable, wrist-down playback, reconnection handoff (`ARCHITECTURE.md` lists what simulators can't prove)

### G6 · Logs you can read off the device

Every `Diagnostics.log` entry also goes to the unified log (subsystem = the app's bundle ID, category = the Diagnostics category; `sync` entries private, the rest public). Playback state changes, queue changes, rejected player actions, playback failures and download state changes log one `notice` line each (categories `playback`, `downloads`; `notice`, because `info` isn't kept in a collected archive), unified log only. Debug builds launched by Xcode or XCTest show private values; Release builds show `<private>`. Episode identifiers, file paths, transport messages and any message containing a URL are private. Read them with:

- simulator: `xcrun simctl spawn <udid> log stream --level info --predicate 'subsystem BEGINSWITH "xyz.kuvshynov.FeedHouse"'`
- phone: Console.app with the iPhone selected, `scripts/device.py trace Logging 120` (cable), or `sudo /usr/bin/log collect --device-udid <udid> --last 5m` then `log show … --predicate 'subsystem == "xyz.kuvshynov.FeedHouse.qa"'` (zsh's builtin `log` shadows `/usr/bin/log`)

Add a line where a state machine changes state; never log credentials, server URLs or account names publicly.

### G7 · Real server (sync)

- simulator: `FEEDHOUSE_REAL_SERVER_API_KEY=$(cat Tests/RealServer/.api-key) python3 Tests/RealServer/run.py` (goPodder from `compose.yml` on 127.0.0.1, disposable login per run)
- phone: the same goPodder over HTTPS through `tailscale serve` (below): `FEEDHOUSE_REAL_SERVER_URL=https://<mac>.<tailnet>.ts.net python3 scripts/device.py test RealGPodderServerUITests`
- scenarios: first connect onto an existing library; play on simulator → sync → resume on phone; offline edits on both sides → reconnect; server 5xx/timeout → backoff and recovery; Full Repair; password changed and account deleted on the server

### G8 · Real feeds (RSS parsing, ingestion)

```sh
FEEDHOUSE_REAL_FEEDS=1 swift test --package-path Packages/FeedHouseCore --scratch-path .build/core-build --filter ZZRealFeedsProbe
```

Fetches the feeds listed in `.build/RealFeeds/feeds.txt` (the listener's subscriptions; extract them from a library copy, never commit them) plus Apple's US top-100 chart, saves each raw feed under `.build/RealFeeds/raw/`, parses it with the real parser, and compares what the XML declares with what was parsed: items, dates, durations, enclosures, GUIDs, titles, notes, chapters, channel title/author/artwork/description. It writes a JSON summary per run and fails when a parsed count drops while the raw count didn't, against the previous run. Needs network (run outside the sandbox); 1–7 minutes. A mismatch is either a parser bug or a new feed shape; either way the raw file becomes a fixture.

First run (113 feeds, ~56,800 items) found one bug: an empty `<itunes:summary>` after a non-empty `<description>` erased the notes (podbean, simplecast). Fixed in `RSSFeedParser`, with `testEmptyElementsKeepValuesASiblingAlreadySet`.

### G9 · Accessibility audit and appearance sweep

```sh
xcrun simctl ui <udid> appearance light   # or dark: XCUIDevice.appearance doesn't reach the app
xcodebuild test -project FeedHouse.xcodeproj -scheme FeedHouse -destination 'platform=iOS Simulator,id=<udid>' CODE_SIGNING_ALLOWED=NO -only-testing:FeedHouseUITests/AccessibilityAuditUITests -resultBundlePath .build/a11y.xcresult
```

Visits 16 screens at the default size and at AX5 (verified: the podcast title measures 33 pt vs 69 pt), runs `performAccessibilityAudit` on each, and attaches a screenshot per screen plus a grouped report. Audit issues are reported, not failed, until the backlog is triaged; an unreachable screen fails. A mode whose appearance didn't apply (measured on Home) is skipped with a hint. Look at the screenshots: the audit misses overlapping rows.

First run (light): 98 issues at the default size, 60 at AX5. AX5 breaks row layout on Home, Podcast detail and History (subtitles cut off, progress bar through text), truncates the dock tabs and mini player, fits one clipped row in the player's queue and chapter panels, and leaves the player's times and "1×" fixed-size. Contrast fails on the dock labels and several grey labels; hit areas are too small on the player grabber, time-remaining and sleep-timer buttons.

## Which gates a change needs

| Change touches | Gates |
|---|---|
| anything | G1, plus an independent `/code-review` of the diff |
| a screen, component, gesture, animation | + G2 |
| `Persistence/`, `Playback/`, queue or listening rules, `FeedHouseCore/Rules` | + G3 |
| a list, a playback-adjacent view, a write path | + G4 |
| `App/` lifecycle, `Sync/`, `Downloads/`, `Backup/`, companion, BG tasks | + G5, G6 (G7 for `Sync/`) |
| `FeedHouseCore/Networking` | + G8 |
| any screen, before a TestFlight build | + G9 and the platform checklist |
| concurrency (`Task`, actors, `@MainActor`, `nonisolated`, delegates) | + `--checks tsan` |
| a TestFlight build | every gate on the phone and watch with the real library |

A gate that couldn't run (no device, server down) is reported as not run, with the reason.

## Feature and interaction inventory

Grep-derived; update it when a screen gains an interaction.

| Feature | Files | Interactions to drive | States |
|---|---|---|---|
| Shell / dock | `App/AppShell*`, `Shared/Components/PlaybackDock` | tab tap, tab reselect pops stack (animated), dock drag/collapse on scroll, keyboard over dock, mini-player controls, morph to player and back | no episode, playing, buffering, keyboard up |
| Player | `Features/Player/*` | play/pause, skip, seek-bar thumb drag + chapter snap, drag lower for half/quarter/fine scrubbing, seek-bar tap off the thumb opens chapters (thumb tap does not), speed dial long-press/drag, chapter picker, queue panel, AirPlay picker, swipe-down dismiss, marquee title | playing, paused, buffering, failed, unknown duration, long title, many chapters |
| Up Next | `Features/Queue/*`, `Player/Components/PlayerQueueView` | drag reorder (both lists), swipe leading (played) and trailing (remove), context menu (all items), VoiceOver actions (Move Up/Down/Top), card → episode detail, groups bar (chip tap and long-press, ✕ clear + Undo, All groups), Clear Play Order in ⋯, Groups sheet (order, pin, search, Clear), After-plan pull-down, Show All | empty, 1, many, current not queued, plan, Stop after the plan, plan finished, Playing Next head |
| Home | `Features/Home/*` | Continue Listening, Your Groups and New Releases taps, group play, swipe actions, context menu | empty, recent listening, queued exclusions, caught-up groups hidden |
| Library / podcast detail | `Features/Library/*`, `Features/PodcastDetail/*`, `Features/Studio/*` | search (keyboard, pop back), filter menu (status, group), + menu, Groups shelf (card, play, suggestion menu), Following pill menu, Add to Group sheet, suggestion banner, episode row menu, swipe actions, catch-up, scroll title collapse | 1 and 5,000 episodes, GUID change, no groups, suggestions |
| Groups | `Groups/*`, `Features/Groups/*` | Group Detail play menu and More menu, Mark All as Played + Undo, Group Settings and its sub-screens (rename, Manage Podcasts, podcast order drag, rotation, filters, downloads, alerts, watch), Delete, Groups list reorder and pins, New Group | no podcasts, caught up, in plan, many groups (`--feedhouse-groups-many`) |
| Episode detail / transcript | `Features/EpisodeDetail/*`, `Features/Transcript/*` | play, queue, download menu, notes links, transcript scroll-follow | long notes, escaped HTML, no transcript |
| History | `Features/History/*` | day groups, filters, search (focus), swipe, context menu | stress fixture |
| Discovery | `Features/AddPodcast/*` | search, RSS URL, preview → follow → back keeps query | offline, already following |
| Downloads | `Features/Downloads/*`, `Downloads/*` | start, cancel, retry, delete, swipe | storage full, failure, offline |
| Settings / sync / backup | `Features/Settings/*`, `Sync/*`, `Backup/*` | gPodder sign-in, Sync Now, Full Repair, iCloud toggle, export sheet | server down, wrong password |
| Listening statistics | `Features/Statistics/*`, `Playback/ListeningStatistics` | Settings › Listening Statistics, Week/Month/All Time, group and podcast rows → detail and back, chart and rows with VoiceOver | never listened, nothing this period, no groups, playing (updates about every 10 s), across midnight, AX sizes (`--feedhouse-listening-statistics`) |
| Watch | `Apps/watchOS`, `Apps/Shared/Companion` | journeys in `WatchJourneysUITests` plus the paired list in G5 | phone reachable / not |

## Platform checklist

What a good iOS podcast app does, beyond its own features. Each item names how it is checked: **auto** (a gate runs it), **sim** (by hand or the simulator tool), **device** (QA build on the phone). Run the whole list before a TestFlight build, and the rows a change touches on every change.

| Area | Must hold | Check |
|---|---|---|
| Background audio | keeps playing locked, backgrounded, with another app in front | device |
| Now Playing | lock screen and Control Center show title, artwork, elapsed, duration, rate; update on seek and speed change | device |
| Remote commands | play/pause, skip ±, scrub, AirPods/EarPods taps, CarPlay-less Bluetooth car controls | device |
| Interruptions | call, Siri, alarm, another app's audio: pause, then resume only when the system says so | device |
| Route changes | headphones out pauses; AirPlay and Bluetooth hand over without losing position | device |
| Resume | exact position after kill, crash, reboot, and an update over real data | device (QA, `seed-library`) |
| Streams | 5-hour episode, missing duration, 404 and redirect enclosures, HTTP-only media, download finishing mid-play | sim + device |
| Network | offline, airplane mode mid-stream and mid-download, Network Link Conditioner (3G, lossy), server 5xx and 429 backoff, captive portal | device |
| Storage | storage full during a download and during a library write | sim (`storageFull` fixture) + device |
| Background work | BG sync, repair and transcription tasks run, expire cleanly and reschedule | device (lldb simulate, G5) |
| Fresh install | empty states read well; each permission (notifications, speech, local network) is asked only when its feature is first used | sim (erase) + device |
| Upgrade | the previous build's real library opens, migrates and keeps listening state | device (QA over QA) |
| Text size | every screen usable at AX5, with Bold Text | auto (G9) + sim |
| Appearance | light and dark, Increase Contrast, Reduce Transparency | auto (G9) + sim |
| Motion | Reduce Motion stops the marquees and tones down the player morph | sim |
| VoiceOver | every control labelled, sensible order, rotor actions on rows (Move Up/Down/Top, Mark Played) | auto (G9 audit) + sim |
| Voice Control, Full Keyboard Access | every button reachable by name and by keyboard | sim |
| Screen sizes | smallest current iPhone (375 pt wide) and Pro Max; Display Zoom | sim (create a small simulator) |
| Language and region | double-length and right-to-left pseudolanguages, 12/24-hour, another region's dates, a feed in Hebrew or Arabic | sim (launch arguments) |
| Time | History day groups across midnight, a time-zone change and a DST switch | auto (unit) + sim |
| Content | very long titles, emoji, HTML entities, empty descriptions, missing artwork | auto (fixtures) + G8 |
| Stability | no leaks after a journey, flat memory over a 2-hour locked playback, no Thread Sanitizer reports, no runtime warnings | device (Leaks, Allocations) + `--checks tsan` |
| Energy | 30 minutes of locked playback without excess CPU or network wakeups | device (Power Profiler) |
| Launch | cold launch to first frame fast on the real library | device (App Launch template) |
| Privacy | no personal data in public log lines; privacy manifest matches the APIs used | review + G6 rule |
| Watch | paired journeys in G5; QA watch app pairs with QA iPhone app only | device |

## Device setup

- **QA build:** `python3 scripts/device.py build` (Debug, fixtures available) or `build --release`. Bundle IDs `xyz.kuvshynov.FeedHouse.qa` and `.qa.watchkitapp`, display name "FeedHouse QA", no iCloud. Installing it also installs the QA watch app, which needs Developer Mode on the watch.
- **First QA build must run from the user's own Terminal** (or Xcode): `xcodebuild` started by an agent can't reach the Xcode account, so it can't create the QA provisioning profiles. After that, agents can rebuild with the cached profiles.
- `devicectl`, `xctrace` and `simctl` need to run outside the agent sandbox (CoreDevice and CoreSimulator XPC).
- Instruments needs the phone **on a cable**. Over Wi-Fi, `xctrace` lists it online but `--launch` times out "waiting for device to boot" and `--attach` can't see its processes, while `devicectl` builds, installs, launches and copies files fine.
- **Fixture launches wipe real settings.** With `FEEDHOUSE_RESET_STATE`, `UITestFixtureCatalog.makeLibraryStore` removes ~15 `UserDefaults.standard` keys (default speed, duration style, download and notification preferences, iCloud Backup switch, recent searches). Harmless in the simulator and in QA; never run fixtures against the listener's app.
- **goPodder:** `docker compose -f Tests/RealServer/compose.yml up -d` (here on the `podknot` Colima profile: `docker --context colima-podknot …`). Test admin credentials are in `Tests/RealServer/.admin`, the API key in `Tests/RealServer/.api-key`; both git-ignored, never pasted anywhere.
- **goPodder for the phone** needs HTTPS (the app allows plain HTTP to loopback only, in Debug). `tailscale serve --bg --https=443 http://127.0.0.1:8080` (the CLI is `/Applications/Tailscale.app/Contents/MacOS/Tailscale`) serves it at `https://<mac>.<tailnet>.ts.net` to the tailnet only, with a real certificate; `tailscale serve --https=443 off` stops it. The phone needs Tailscale connected.
- The phone's library is the best performance and migration fixture. It lives in `.build/` or `artifacts/` (both git-ignored); never commit or upload it.
