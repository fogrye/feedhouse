# PodKnot — rebuild handoff

**Status: design only.** The app, package, XcodeGen spec, and tests described here are to be implemented by the next agent. No predecessor source is restored and no generated Xcode project is checked in.

## Read in this order

1. [MVP scope](MVP-SwiftUI-Plan.md) — authoritative features and omissions.
2. [Architecture](docs/Architecture.md) — proposed directory tree, target graph, XcodeGen YAML, persistence, predecessor reuse, and watchOS boundary.
3. [Player design](docs/Player-Design.md) — proxy ownership, commands, time updates, artwork preparation, and presentation.
4. [Design handoff](docs/Design-Handoff.md) — current Sketch frame IDs, all MVP screens/components, states, accessibility, and visual expectations.
5. [Implementation plan](docs/Implementation-Plan.md) — parallel work slices, test scenarios, exact gate commands, and completion checklist.

## Fixed boundaries

- iPhone, iOS 26+, local-first. Four tabs: Home, Library, Up Next, Settings; fresh installs start in actionable empty Library.
- One app target, one small local `PodKnotCore` Swift package, app unit/integration tests, and XCUITests. Feature folders are not separate modules.
- `project.yml` will be the XcodeGen source of truth; `xcodegen generate` produces the `.xcodeproj` opened in Xcode. The YAML is a proposal inside Architecture.md until implementation begins.
- Shared Core contains value models, networking/parsing, and pure rules. SwiftUI, SwiftData storage, AVFoundation, and device lifecycle stay outside Core.
- Player views render a prepared `PlayerProxy`, never a directly observed playback-session/engine protocol. `PlaybackController` remains the sole playback/queue authority. A visual transition proxy is a frozen rendering aid, not a second player.
- Reuse proven algorithms and regression scenarios from `dev` commit `933aba9cf68018a19f1a24fe5c8a809b5f0111f8`; do not import the old application graph wholesale.
- watchOS and gPodder sync are deferred features with explicit future insertion points, not empty targets, account screens, or protocol scaffolding in the MVP.

## Instructions for the implementing agent

Implement the phases in Implementation-Plan.md. Freeze each phase's shared contracts before dispatching disjoint feature work; the integration owner alone changes app composition and project membership. Run incremental build, relevant tests, focused UI checks, and inspect screenshots before advancing. Use the MVP scope when legacy code or Sketch includes additional features. Do not commit unless requested.

## Environment caveat

XcodeGen 2.46.0 and Xcode 27.0 (27A266a) are installed. Simulator enumeration currently fails with exit 72: loaded CoreSimulator service 1051.55 does not match framework 1171.7, and automatic replacement was denied. Runtime validation must wait for that environment issue to be resolved; it does not block this design handoff. No app build, tests, or simulator-layout verification is claimed here.

## Design verification performed

- `xcodegen --version` and `xcodebuild -version`: exit 0; versions above.
- `xcodegen dump --spec /tmp/podknot-design-spec-bcrq969w/project.yml --type parsed-json`: exit 0. The embedded YAML parsed; the temporary file was removed. This is not project generation or an app build.
- `git cat-file --batch-check`: exit 0; all 38 cited predecessor paths resolve at the pinned commit.
- Read-only Sketch probe: all 66 cited IDs resolve on the current Screens/Components pages, not archives or reviews. Inspected Home, Search Results, and No Chapters player captures; opaque content bands, native-style search, and ambient player/control hierarchy match the handoff. Captures were inline MCP images; no screenshot file paths were emitted.
- Handoff assertions cover all nine screens and ten shared components. The original MVP plan remains unchanged. Build, unit tests, XCUITests, simulator screenshots, and device behavior remain the implementing agent's gates.
