# FeedHouse

Architecture, ownership and the reasons behind these rules: `ARCHITECTURE.md`.

## Disk space

This Mac has little free disk, and several sessions often run at once. Sessions have filled it with build output before (55 GB in this repo at the last cleanup), so every build, test run and trace has to clean up after itself.

- Check `df -h /` before a build, test run or trace. Under 20 GB free, clean up your own output first; under 10 GB, stop and tell the user.
- Reuse derived data: `-derivedDataPath .build/ValidationDerived` (what `scripts/validate.py` uses), `.build/DeviceDerived` for device builds. Never make a new `-derivedDataPath` per task or attempt; each one costs about 1 GB.
- One result bundle per scenario, at `.build/Results/<scenario>.xcresult`. Before rerunning, clear it with `python3 scripts/cleanup.py --result <scenario>`; don't add a new name per attempt. Screenshots, logs, recordings and traces go in `/tmp/feedhouse`, not `.build/` or `build/`. Throwaway probe tests are named `ZZ*.swift`.
- Never `rm -rf` by hand in this repo or `/tmp/feedhouse`: every deletion goes through `scripts/cleanup.py`. If it can't remove what you need, extend the script; don't work around it.
- Reuse an existing simulator. Don't create new ones.
- A worktree carries its own `.build` (1–4 GB). Delete it when you stop, and `git worktree remove` the worktree once its work is merged.
- Before you finish, delete what you created: `python3 scripts/cleanup.py` (add `--devices` to remove FeedHouse QA from the phone and watch). Leave other sessions' output alone, and ask before touching `artifacts/` (backups of the listener's data) or `.build/LocalFirstMigrationBaseline` (old-schema stores).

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

## Publishing to TestFlight

"Commit and publish" means TestFlight, not `git push` (`origin` is the upstream YourPods repo with unrelated history; never push to it unasked).

1. Bump `CURRENT_PROJECT_VERSION` in both targets of `project.yml`, commit `chore: build N`, run `xcodegen generate`.
2. Archive and upload in one shell with only system tools, or the export fails with "missing Xcode-Token":
   ```sh
   export PATH=/usr/bin:/bin:/usr/sbin:/sbin
   xcodebuild -project FeedHouse.xcodeproj -scheme FeedHouseRelease -configuration Release -destination 'generic/platform=iOS' -archivePath <dir>/FeedHouse.xcarchive -derivedDataPath .build/DeviceDerived -allowProvisioningUpdates archive -quiet
   xcodebuild -exportArchive -archivePath <dir>/FeedHouse.xcarchive -exportOptionsPlist <plist> -exportPath <dir>/export -allowProvisioningUpdates
   ```
   The plist has `method` = `app-store-connect`, `destination` = `upload`, `signingStyle` = `automatic`. This uploads to App Store Connect for TestFlight only; it never submits for App Store review. "Release" is the build configuration TestFlight requires, and `FeedHouseRelease` is the scheme that builds it. Repeated "exited 0 but produced no further output" lines are harmless; success prints "Uploading to App Store Connect".
3. If the export still fails, move the archive to `~/Library/Developer/Xcode/Archives/<date>/` and tell the user to upload it from Organizer. Delete the temp archive and plist afterwards.
