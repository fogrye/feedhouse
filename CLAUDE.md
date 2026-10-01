# PodKnot

Architecture, ownership and the reasons behind these rules: `ARCHITECTURE.md`.

## Before committing

1. `swiftlint lint --strict --config .swiftlint.yml` passes. Don't silence `library_fetch`, `episode_table_scan` or `view_all_episodes` without a written reason on the `disable:next` line.
2. Changed `Persistence/`: run `PodKnotTests/LibraryWorkTests` and `PodKnotTests/LibraryStoreIntegrationTests`. A new write path gets a case in `LibraryWorkTests`.
3. Changed a screen: build and run its `PodKnotUITests` scenario. `python3 scripts/validate.py --checks lint unit` covers the rest.
4. Check the diff against these rules (details in `ARCHITECTURE.md`, Performance rules):
   - Episodes are fetched by key or predicate, never by loading the episode table.
   - Record fields are written only when the value differs.
   - Writes don't rebuild the library snapshot.
   - Screens read `episode(id:)`, `recentEpisodeIDs` or `feedSummaries`, not `allEpisodes` (whole-feed and history lists excepted).
   - No large collections as view properties; pass IDs or small values.
   - Only leaf views read `player.clock`, and they pass rounded values or an active index down.
   - `@AppStorage` lives in leaf views only.
   - Subviews taking closures under frequently updating parents are `Equatable` and use `.equatable()`.
5. A new list screen or playback-adjacent view: check its redraws with `Self._printChanges()` during playback and a library edit, then remove the call. These rules stand in for render-count tests, which the project doesn't have.
