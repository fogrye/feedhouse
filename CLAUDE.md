# FeedHouse

Architecture, ownership and the reasons behind these rules: `ARCHITECTURE.md`.

## Disk space

This Mac has little free disk, and several sessions often run at once. Sessions have filled it with build output before (55 GB in this repo at the last cleanup), so every build, test run and trace has to clean up after itself.

- Check `df -h /` before a build, test run or trace. Under 20 GB free, clean up your own output first; under 10 GB, stop and tell the user.
- Reuse derived data: `-derivedDataPath .build/ValidationDerived` (what `scripts/validate.py` uses), `.build/DeviceDerived` for device builds. Never make a new `-derivedDataPath` per task or attempt; each one costs about 1 GB.
- One result bundle per scenario, at `.build/Results/<scenario>.xcresult`. Delete it before rerunning; don't add a new name per attempt. Screenshots, logs and traces go in your scratchpad, not `.build/` or `build/`.
- Reuse an existing simulator. Don't create new ones.
- A worktree carries its own `.build` (1–4 GB). Delete it when you stop, and `git worktree remove` the worktree once its work is merged.
- Before you finish, delete what you created. Leave other sessions' output alone, and ask before touching `artifacts/` (backups of the listener's data) or `.build/LocalFirstMigrationBaseline` (old-schema stores).

## Before committing

1. `swiftlint lint --strict --config .swiftlint.yml` passes. Don't silence `library_fetch`, `episode_table_scan` or `view_all_episodes` without a written reason on the `disable:next` line.
2. Changed `Persistence/`: run `FeedHouseTests/LibraryWorkTests` and `FeedHouseTests/LibraryStoreIntegrationTests`. A new write path gets a case in `LibraryWorkTests`.
3. Changed a screen: build and run its `FeedHouseUITests` scenario. `python3 scripts/validate.py --checks lint unit` covers the rest.
4. Check the diff against these rules (details in `ARCHITECTURE.md`, Performance rules):
   - Episodes are fetched by key or predicate, never by loading the episode table.
   - Record fields are written only when the value differs.
   - Writes don't rebuild the library snapshot.
   - Screens read `episode(id:)`, `recentEpisodeIDs` or `feedSummaries`, not `allEpisodes` (whole-feed and history lists excepted).
   - No large collections as view properties; pass IDs or small values.
   - Only leaf views read `player.clock`, and they pass rounded values or an active index down.
   - `@AppStorage` lives in leaf views only.
   - Subviews taking closures under frequently updating parents are `Equatable` and use `.equatable()`.
5. Run the gates `REVIEW.md` lists for what the diff touches, and report each as passed, failed or not run. Passing steps 1–4 isn't a review.
