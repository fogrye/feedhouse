#!/usr/bin/env python3
"""Build a migration fixture from the pre-V6 8af6020d historical SwiftData schema.

Run from the repository root: python3 scripts/generate-historical-library-fixture.py
The old declarations are extracted verbatim from git history, not the current models.
"""
import pathlib
import sqlite3
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
REVISION = "8af6020d"
SOURCE = "Apps/iOS/FeedHouse/Library/LibraryModels.swift"
DESTINATION = ROOT / "Tests/FeedHouseTests/Fixtures/baseline-v5.store"

historical = subprocess.check_output(
    ["git", "show", f"{REVISION}:{SOURCE}"], cwd=ROOT, text=True
)
assert historical.count("enum SchemaV5: VersionedSchema") == 1
assert "enum SchemaV6: VersionedSchema" not in historical
schema = historical[historical.index("enum SchemaV1: VersionedSchema"):]

seed = r'''
import Foundation
import SwiftData

let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let schema = Schema(versionedSchema: SchemaV5.self)
let configuration = ModelConfiguration("Library", schema: schema, url: destination, cloudKitDatabase: .none)
let container = try ModelContainer(for: schema, configurations: [configuration])
let context = ModelContext(container)
context.autosaveEnabled = false
let podcast = StoredPodcastRecord(
    feedID: "legacy-feed", requestedURL: "https://example.com/legacy.xml",
    effectiveURL: "https://example.com/legacy.xml", title: "Historical V5",
    author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
)
context.insert(podcast)
let episode = StoredEpisodeRecord()
episode.stableID = "11:legacy-feedlegacy"
episode.feedID = "legacy-feed"
episode.guid = "legacy"
episode.title = "Historical episode"
episode.enclosureURL = "https://example.com/legacy.mp3"
episode.progress = 19
episode.queuePosition = 0
episode.downloadRelativePath = "downloads/legacy.mp3"
episode.downloadByteCount = 5
context.insert(episode)
let playback = StoredPlaybackRecord()
playback.currentEpisodeKey = episode.stableID
playback.position = 19
context.insert(playback)
let account = StoredSyncAccountRecord(
    generation: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
    serverURL: "https://sync.example.com", username: "historical", deviceID: "phone",
    actionCursor: 42
)
context.insert(account)
let marker = StoredSyncMarkerRecord(
    markerKey: "22222222-2222-2222-2222-222222222222", generation: UUID(uuidString: account.generation)!,
    domainRaw: "subscription", entityID: podcast.feedID,
    modifiedAt: Date(timeIntervalSince1970: 1_700_000_000)
)
context.insert(marker)
try context.save()
'''

DESTINATION.parent.mkdir(parents=True, exist_ok=True)
if DESTINATION.exists():
    raise SystemExit(f"Refusing to replace existing fixture: {DESTINATION}")
with tempfile.TemporaryDirectory() as temporary:
    source = pathlib.Path(temporary) / "main.swift"
    binary = pathlib.Path(temporary) / "seed"
    source.write_text("import Foundation\nimport SwiftData\n" + schema + "\n" + seed)
    subprocess.run(["swiftc", str(source), "-o", str(binary)], check=True)
    subprocess.run([str(binary), str(DESTINATION)], check=True)

# SQLite's WAL may still contain committed rows when SwiftData closes. Checkpoint before
# distributing the one-file fixture so the test never relies on ephemeral sidecars.
with sqlite3.connect(DESTINATION) as database:
    result = database.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
    if result[0] != 0:
        raise RuntimeError(f"Could not checkpoint historical store: {result}")
for suffix in ("-wal", "-shm"):
    (DESTINATION.parent / (DESTINATION.name + suffix)).unlink(missing_ok=True)
print(DESTINATION)
