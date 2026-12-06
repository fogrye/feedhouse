#!/usr/bin/env python3
"""Run the same safety, unit, UI smoke, and Release checks locally and in CI.

With no arguments everything runs in sequence on this machine. CI (.github/workflows/quality.yml) runs the same
checks as parallel jobs, each calling one stage:

  --stage quick      lint and the FeedHouseCore package tests
  --stage build      xcodegen and the iPhone build-for-testing only (no simulator is booted); the resulting
                     Build/Products folder (apps, test bundles, .xctestrun) is all the test stages need
  --stage unit       unit tests
  --stage ui         UI smoke scenarios; --shard K/N runs the K-th of N groups balanced by UI_SCENARIO_SECONDS
  --stage watch-build xcodegen and the Watch build-for-testing only (no simulator is booted); the Debug-watchsimulator
                     folder and FeedHouseWatch_*.xctestrun in Build/Products are all the Watch test stage needs
  --stage watch      Watch UI tests (building them first unless --xctestrun is given); --shard K/N runs the K-th of N
                     groups of Watch UI test classes balanced by WATCH_CLASS_SECONDS
  --stage release    Release build
  --xctestrun PATH   with unit/ui/watch: run prebuilt products (a Products folder, or the FeedHouse_*.xctestrun /
                     FeedHouseWatch_*.xctestrun in it) with test-without-building: no xcodegen, no project, no compile
  --boot ios|watchos start booting the simulator the tests will use, then exit, so the boot overlaps downloads; on CI
                     the watch is unpaired from its iPhone first, because a paired watch uninstalls the Watch app
  --collect-crashes  after a failed test step: copy crash reports and simulator state into .build/Validation/crashes
  --prepare-cache    make a restored DerivedData or SwiftPM cache usable (file mtimes from git, ignore inodes)

Building and testing have separate time limits: a cold build (fresh CI runner) takes tens of minutes, a test run
only a few, so tests keep a tight hang guard while compile steps get BUILD_TIMEOUT. CI caches
.build/ValidationDerived between runs (see .github/workflows/quality.yml). Test runs go through run_tests(), which
retries once on rebooted simulators when the runner never started a test (a hosted-simulator flake)."""

import argparse
from datetime import datetime, timezone
import json
import os
import itertools
import plistlib
from pathlib import Path
import re
import shutil
import signal
import subprocess
import threading
import time
import sys

ROOT = Path(__file__).resolve().parents[1]
UI_SCENARIOS = [
    "AddPodcastUITests/testFollowingPreviewOpensDetailAndBackRetainsQuery",
    "AddPodcastUITests/testRSSSearchShowsResultBeforeOpeningPreview",
    "AppShellUITests/testPlayerAndLibraryNavigationSurviveTabSwitch",
    "DownloadsUITests/testDownloadsRetryAndStorageRecovery",
    "PlayerUITests/testExpandedPlayerPlayPauseTransitions",
    "PlayerUITests/testPlayerChapterPickerSelectsAChapterAndSeeksPlayback",
    "UpNextPlanUITests/testWhatHappensWhenGroupsAreChosenInOrderOnTheUpNextBar",
    "GPodderProtocolUITests/testNextcloudDetailPullAndQueuedPlaybackPost",
]

# Seconds each smoke scenario took on the hosted CI runner (UpNextPlan alone ranges 60-120 s). `--shard K/N` uses
# them to give every shard about the same total; a test missing here (a --scope run) counts DEFAULT_UI_SECONDS.
UI_SCENARIO_SECONDS = {
    "AddPodcastUITests/testFollowingPreviewOpensDetailAndBackRetainsQuery": 53,
    "AddPodcastUITests/testRSSSearchShowsResultBeforeOpeningPreview": 35,
    "AppShellUITests/testPlayerAndLibraryNavigationSurviveTabSwitch": 37,
    "DownloadsUITests/testDownloadsRetryAndStorageRecovery": 53,
    "PlayerUITests/testExpandedPlayerPlayPauseTransitions": 24,
    "PlayerUITests/testPlayerChapterPickerSelectsAChapterAndSeeksPlayback": 46,
    "UpNextPlanUITests/testWhatHappensWhenGroupsAreChosenInOrderOnTheUpNextBar": 90,
    "GPodderProtocolUITests/testNextcloudDetailPullAndQueuedPlaybackPost": 59,
}
DEFAULT_UI_SECONDS = 60


def parse_shard(text):
    match = re.fullmatch(r"(\d+)/(\d+)", text)
    if not match or not 1 <= int(match[1]) <= int(match[2]):
        raise argparse.ArgumentTypeError("expected K/N with 1 <= K <= N, e.g. 2/3")
    return int(match[1]), int(match[2])


def shard_tests(tests, shard, durations=None, default=None):
    """The K-th of N groups of `tests` (as `<target>/<name>`, a UI scenario or a Watch test class) with near-equal
    total duration, filled longest first; deterministic, so every shard job computes the same split. Keeps the
    original order. Durations default to the UI smoke scenarios'."""
    index, count = shard
    durations = UI_SCENARIO_SECONDS if durations is None else durations
    default = DEFAULT_UI_SECONDS if default is None else default

    def seconds(test):
        return durations.get(test.partition("/")[2], default)

    loads, groups = [0] * count, [set() for _ in range(count)]
    for test in sorted(tests, key=lambda item: (-seconds(item), item)):
        lightest = loads.index(min(loads))
        groups[lightest].add(test)
        loads[lightest] += seconds(test)
    return [test for test in tests if test in groups[index - 1]]


# Test classes are grouped by scope folder (App, Library, Playback, …) in both iPhone test targets.
SCOPED_TARGETS = ["FeedHouseTests", "FeedHouseUITests"]
# Run on request: a real server, the slow accessibility sweep (G9), real-library performance on a phone (G4).
OPT_IN_UI_CLASSES = {"RealGPodderServerUITests", "AccessibilityAuditUITests", "RealLibraryPerformanceUITests"}


def scopes():
    return sorted({folder.name for target in SCOPED_TARGETS for folder in (ROOT / "Tests" / target).iterdir()
                   if folder.is_dir() and any(folder.glob("*Tests.swift"))})


def scoped_classes(target, names):
    classes = []
    for name in names:
        for source in sorted((ROOT / "Tests" / target / name).glob("*.swift")):
            classes += re.findall(r"^(?:@MainActor\s+)?(?:final\s+)?class\s+(\w+Tests)\s*:", source.read_text(), re.M)
    return [name for name in classes if name not in OPT_IN_UI_CLASSES]


# Watch UI test classes (Tests/FeedHouseWatchUITests) all derive from this base class.
WATCH_UI_TARGET = "FeedHouseWatchUITests"
WATCH_TEST_BASE = "WatchUITestCase"
# Run on request: needs FeedHouse running on the paired iPhone simulator.
OPT_IN_WATCH_CLASSES = {"WatchPairedPlayOnUITests"}
# Seconds each Watch UI class took on the hosted CI runner, for `--shard K/N` (the Downloads and Empty-state classes
# were measured together, about 108 s). A class missing here counts DEFAULT_WATCH_SECONDS.
WATCH_CLASS_SECONDS = {
    "WatchPhoneRouteUITests": 463,
    "WatchLocalPlaybackUITests": 347,
    "WatchDownloadsUITests": 70,
    "WatchEmptyStateUITests": 38,
}
DEFAULT_WATCH_SECONDS = 120


def watch_ui_tests():
    """`FeedHouseWatchUITests/<Class>` for every Watch UI test class in the sources except the opt-in ones. The list
    is read from the sources, so a new class is run without editing this script; a class this can't classify
    fails loudly rather than going untested."""
    tests = []
    for source in sorted((ROOT / "Tests" / WATCH_UI_TARGET).glob("*.swift")):
        declarations = re.findall(r"^(?:@MainActor\s+)?(?:final\s+)?class\s+(\w+)\s*:\s*(\w+)", source.read_text(), re.M)
        for name, base in declarations:
            if name == WATCH_TEST_BASE or name in OPT_IN_WATCH_CLASSES:
                continue
            if base != WATCH_TEST_BASE:
                sys.exit(f"{source.name}: class {name} doesn't derive from {WATCH_TEST_BASE}; "
                         "scripts/validate.py can't tell whether it is a Watch UI test")
            tests.append(f"{WATCH_UI_TARGET}/{name}")
    if not tests:
        sys.exit(f"No Watch UI test classes found in Tests/{WATCH_UI_TARGET}")
    return tests


# Source folders → the test scope that exercises them. Anything unmatched (shared components, project
# files, test support) runs every scope.
CHANGE_SCOPES = [
    ("Apps/iOS/FeedHouse/Features/Player/", "Playback"), ("Apps/iOS/FeedHouse/Features/Queue/", "Playback"),
    ("Apps/iOS/FeedHouse/Playback/", "Playback"),
    ("Apps/iOS/FeedHouse/Features/Home/", "Library"), ("Apps/iOS/FeedHouse/Features/Library/", "Library"),
    ("Apps/iOS/FeedHouse/Features/PodcastDetail/", "Library"), ("Apps/iOS/FeedHouse/Features/EpisodeDetail/", "Library"),
    ("Apps/iOS/FeedHouse/Features/Studio/", "Library"), ("Apps/iOS/FeedHouse/Features/History/", "Library"),
    ("Apps/iOS/FeedHouse/Features/Transcript/", "Library"), ("Apps/iOS/FeedHouse/Persistence/", "Library"),
    ("Apps/iOS/FeedHouse/Backup/", "Library"), ("Apps/iOS/FeedHouse/Transcripts/", "Library"),
    ("Apps/iOS/FeedHouse/Features/AddPodcast/", "Discovery"),
    ("Apps/iOS/FeedHouse/Features/Downloads/", "Downloads"), ("Apps/iOS/FeedHouse/Downloads/", "Downloads"),
    ("Apps/iOS/FeedHouse/Features/Settings/", "Settings"), ("Apps/iOS/FeedHouse/Features/Settings/", "Statistics"),
    ("Apps/iOS/FeedHouse/Features/Statistics/", "Statistics"), ("Apps/iOS/FeedHouse/Features/Statistics/", "Settings"),
    ("Apps/iOS/FeedHouse/Sync/", "Sync"), ("Apps/Shared/", "Sync"),
    ("Apps/iOS/FeedHouse/Services/", "Services"),
    ("Apps/iOS/FeedHouse/App/", "App"), ("Apps/iOS/FeedHouse/Features/Diagnostics/", "App"),
]
NO_IOS_TESTS = ("Apps/watchOS/", "Tests/FeedHouseWatchUITests/", "Tests/RealServer/", "Packages/", "scripts/",
                ".github/", "Config/")


def changed_files(base):
    committed = subprocess.check_output(["git", "diff", "--name-only", f"{base}...HEAD"], cwd=ROOT, text=True)
    local = subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=all"], cwd=ROOT, text=True)
    paths = set(committed.split())
    for line in local.splitlines():
        paths.update(part.strip() for part in line[3:].split(" -> "))
    return sorted(path for path in paths if path)


def changed_checks(base):
    """Picks the checks and scopes a change needs; returns (checks, scopes or None for every scope)."""
    checks, selected = {"lint"}, set()
    every_scope = False
    for path in changed_files(base):
        if path.endswith(".md"):
            continue
        if path.startswith("Packages/FeedHouseCore/"):
            checks.add("core")
        if path.startswith(("Apps/watchOS/", "Apps/Shared/", "Tests/FeedHouseWatchUITests/")):
            checks.add("watch")
        if path.startswith(NO_IOS_TESTS) and not path.startswith("Packages/FeedHouseCore/Sources/"):
            continue
        checks.update({"unit", "ui"})
        test_scope = next((path.split("/")[2] for target in SCOPED_TARGETS
                           if path.startswith(f"Tests/{target}/") and path.count("/") >= 3), None)
        source_scopes = {scope for prefix, scope in CHANGE_SCOPES if path.startswith(prefix)}
        scope = {test_scope} if test_scope in scopes() else source_scopes
        if scope:
            selected.update(scope)
        else:
            every_scope = True
    return checks, None if every_scope else sorted(selected)


# Whole-command guards. Compiling commands get BUILD_TIMEOUT: a cold CI runner builds the iPhone app, Watch app,
# widgets and test bundles from scratch, which takes far longer than any test run. The test-run guards are sized to
# the normal CI duration (unit ~9 min, UI smoke ~9 min in all, a Watch UI shard ~8 min) with headroom for the hosted
# runner's slow stretches, when a single UI step can take seconds and one tap 40 s. They only stop a run that is stuck
# as a whole; the per-test allowance below is the real hang guard. Each is shorter than the `timeout-minutes` of the
# workflow step running it (.github/workflows/quality.yml), which also has to fit the simulator boot (BOOT_TIMEOUT):
# Python then kills xcodebuild first, reports where it stood and leaves the step time to upload the partial results.
BUILD_TIMEOUT = 2700
WATCH_BUILD_TIMEOUT = 1500
UNIT_TEST_TIMEOUT = 1200
UI_TEST_TIMEOUT = 1200
WATCH_TEST_TIMEOUT = 1200
BOOT_TIMEOUT = 600
# A running test command prints a progress line this often, and gets this long to finish writing its result bundle
# after the interrupt that follows a timeout, before it is killed.
HEARTBEAT_SECONDS = 60
INTERRUPT_GRACE_SECONDS = 30


def test_allowance():
    """Per-test hang guard in seconds (xcodebuild's default allowance, which a test may raise for itself).

    120 locally. Hosted CI runners are 2-3x slower than a laptop and stall for stretches, so GitHub Actions gets 300.
    FEEDHOUSE_TEST_ALLOWANCE overrides both."""
    override = os.environ.get("FEEDHOUSE_TEST_ALLOWANCE")
    if override:
        return int(override)
    return 300 if os.environ.get("GITHUB_ACTIONS") == "true" else 120


def run(*args, timeout=900):
    print("+", " ".join(str(arg) for arg in args), flush=True)
    subprocess.run([str(arg) for arg in args], cwd=ROOT, check=True, timeout=timeout)


TEST_CASE_LINE = re.compile(r"^Test [Cc]ase '.*' (?:started|passed|failed)")


def run_streaming(*args, timeout=900, heartbeat=HEARTBEAT_SECONDS):
    """Like run(), but returns (exit code, output) instead of raising on failure, so the caller can tell an
    infrastructure failure from a failing test. Output is still echoed live, and every `heartbeat` seconds a line
    says how long the command has run and what it printed last, so a log that is cut off still shows where it was.
    After `timeout` seconds the command is interrupted (so xcodebuild can finish its result bundle), then killed;
    TimeoutExpired carries the output so far."""
    print("+", " ".join(str(arg) for arg in args), flush=True)
    # Its own process group: on a timeout the whole tree (xcodebuild's runners and simulator helpers too) is signalled,
    # because a grandchild that keeps the output pipe open would otherwise leave this function reading until it exits.
    process = subprocess.Popen([str(arg) for arg in args], cwd=ROOT, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, text=True, errors="replace", start_new_session=True)
    started = time.monotonic()
    seen = {"at": started, "line": "", "test": ""}
    timed_out, finished = threading.Event(), threading.Event()

    def signal_group(number):
        try:
            os.killpg(process.pid, number)
        except ProcessLookupError:
            pass

    def expire():
        timed_out.set()
        signal_group(signal.SIGINT)
        try:
            process.wait(INTERRUPT_GRACE_SECONDS)
        except subprocess.TimeoutExpired:
            pass
        signal_group(signal.SIGKILL)

    def beat():
        while not finished.wait(heartbeat):
            now = time.monotonic()
            print(f"[heartbeat {now - started:.0f}s] last test event: {seen['test'] or 'none yet'}; "
                  f"last output {now - seen['at']:.0f}s ago: {seen['line'] or 'none'}", flush=True)

    timer = threading.Timer(timeout, expire)
    timer.start()
    threading.Thread(target=beat, daemon=True).start()
    lines = []
    try:
        for line in process.stdout:
            print(line, end="", flush=True)
            lines.append(line)
            seen["at"], seen["line"] = time.monotonic(), line.strip()[:200]
            if TEST_CASE_LINE.match(line):
                seen["test"] = seen["line"]
        process.wait()
    finally:
        timer.cancel()
        finished.set()
        if process.poll() is None:
            signal_group(signal.SIGKILL)
    if timed_out.is_set():
        raise subprocess.TimeoutExpired(args, timeout, output="".join(lines))
    return process.returncode, "".join(lines)


# A crash leaves its report in this Mac's DiagnosticReports folder, and a watchOS simulator also writes into its own
# data folder. CI finds either after a failing run; the failure report lists what appeared since this process started.
STARTED_AT = time.time()
HOST_CRASH_FOLDER = Path.home() / "Library/Logs/DiagnosticReports"
SIMULATOR_DEVICES = Path.home() / "Library/Developer/CoreSimulator/Devices"
COLLECTED_CRASHES = ROOT / ".build/Validation/crashes"


def crash_reports(since=0.0):
    """(source label, path) of every crash report written at or after `since` (a time.time() value): the files
    directly in this Mac's DiagnosticReports and in each simulator's CrashReporter folder (not their Retired folders)."""
    folders = [("host", HOST_CRASH_FOLDER)]
    if SIMULATOR_DEVICES.is_dir():
        folders += [(f"simulator-{device.name}", device / "data/Library/Logs/CrashReporter")
                    for device in sorted(SIMULATOR_DEVICES.iterdir())]
    return [(label, path) for label, folder in folders if folder.is_dir()
            for path in sorted(folder.iterdir()) if path.is_file() and path.stat().st_mtime >= since]


def report_crashes():
    """Prints the names of the crash reports written since this run started, so a failure that killed the app under
    test says so in the log (the reports themselves are in the collected artifacts)."""
    found = crash_reports(STARTED_AT)
    print(f"Crash reports since this run started: {len(found)}"
          + "".join(f"\n  {label}: {path.name}" for label, path in found), flush=True)


def simulator_output(*args, timeout=120):
    """Stdout of an `xcrun simctl` command for the diagnostics, or the reason it gave none."""
    try:
        done = subprocess.run(["xcrun", "simctl", *args], cwd=ROOT, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return f"xcrun simctl {' '.join(args)} did not answer within {timeout} s\n"
    if done.returncode == 0:
        return done.stdout
    return f"xcrun simctl {' '.join(args)} exited {done.returncode}: {done.stderr}"


def collect_crashes(destination):
    """Copies every crash report on this machine into `destination`, one folder per source, and beside them what
    explains an app that vanished from a simulator: the simulator and pairing state, which FeedHouse apps each booted
    simulator still has installed, and its log lines about FeedHouse from the daemons that start, stop, install and
    remove apps (how a process exited, and who uninstalled it). CI runs this after a failed test step, so nothing
    here may fail the step."""
    destination.mkdir(parents=True, exist_ok=True)
    reports = crash_reports()
    for label, path in reports:
        (destination / label).mkdir(exist_ok=True)
        shutil.copy2(path, destination / label / path.name)
    state = [simulator_output("list", "devices", "booted"), simulator_output("list", "pairs")]
    try:
        listing = json.loads(simulator_output("list", "devices", "booted", "--json"))["devices"]
    except (ValueError, KeyError):
        listing = {}
    booted = [device["udid"] for devices in listing.values() for device in devices]
    for udid in booted:
        installed = [line.strip() for line in simulator_output("listapps", udid).splitlines()
                     if "CFBundleIdentifier" in line and "xyz.kuvshynov.FeedHouse" in line]
        state.append(f"FeedHouse apps installed on {udid}: {installed or 'none'}\n")
        (destination / f"log-{udid}.txt").write_text(simulator_output(
            "spawn", udid, "log", "show", "--last", "60m", "--style", "compact", "--predicate",
            'eventMessage CONTAINS "xyz.kuvshynov.FeedHouse" AND process IN '
            '{"runningboardd", "Carousel", "SpringBoard", "appconduitd", "installcoordinationd"}', timeout=300))
    (destination / "simulators.txt").write_text("\n".join(state))
    print(f"Collected {len(reports)} crash report(s) and the state of {len(booted)} booted simulator(s) into "
          f"{destination}", flush=True)


# Snapshot references (Tests/FeedHouseTests/**/__Snapshots__) are recorded on an iPhone 17 Pro; the iPhone 18 Pro
# has the same 402 x 874 pt screen and Dynamic Island insets.
SNAPSHOT_REFERENCE_MODELS = {"iPhone 17 Pro", "iPhone 18 Pro"}


def paired_phones():
    """Maps each watch simulator's UDID to the UDID of the iPhone simulator it is paired with."""
    listing = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "pairs", "--json"], text=True))
    return {pair["watch"]["udid"]: pair["phone"]["udid"] for pair in listing.get("pairs", {}).values()}


def unpair_watch(identifier):
    """Removes the pair the watch simulator `identifier` belongs to and reports whether it ends up unpaired.

    A paired watch asks its iPhone which apps to keep. FeedHouseWatch is a dependent Watch app
    (WKRunsIndependentlyOfCompanionApp is false) and the iPhone simulator has no FeedHouse, so once the first sync
    lands, shortly after both have booted (minutes on a hosted runner), the iPhone's AppConduit sends a deletion
    list ("ACXGizmoSyncConnection handleDeletionListMessage: Uninstalling xyz.kuvshynov.FeedHouse.watchkitapp" in
    the watch's log) and the watch uninstalls the app under test: the running test fails with "Application ... is
    not running" and the next launch with "FBSApplicationLibrary returned nil". An unpaired watch has no phone to
    ask and keeps the app, as the unpaired watch on a developer's Mac does."""
    listing = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "pairs", "--json"], text=True))
    for pair, devices in listing.get("pairs", {}).items():
        if devices["watch"]["udid"] == identifier:
            done = subprocess.run(["xcrun", "simctl", "unpair", pair], cwd=ROOT, capture_output=True, text=True,
                                  timeout=120)
            if done.returncode != 0:
                print(f"::warning::Could not unpair the watch {identifier} from its iPhone: {done.stderr.strip()}",
                      flush=True)
                return False
            print(f"Unpaired the watch {identifier} from its iPhone {devices['phone']['udid']}", flush=True)
    return True


def boot_simulator(identifier, booted):
    if not booted:
        run("xcrun", "simctl", "boot", identifier)
    run("xcrun", "simctl", "bootstatus", identifier, "-b", timeout=BOOT_TIMEOUT)


def destination(platform="iOS"):
    setting = "FEEDHOUSE_WATCH_TEST_DESTINATION" if platform == "watchOS" else "FEEDHOUSE_TEST_DESTINATION"
    configured = os.environ.get(setting)
    if configured:
        return configured
    listing = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "--json"], text=True
    ))
    available = {device["udid"]: device for devices in listing["devices"].values() for device in devices}
    phones = paired_phones() if platform == "watchOS" else {}
    candidates = []
    for runtime, devices in listing["devices"].items():
        prefix = f".{platform}-"
        if prefix not in runtime:
            continue
        parts = runtime.split(prefix, 1)[1].split("-")
        version = tuple(int(part) for part in itertools.takewhile(str.isdigit, parts))
        if version < (26,):
            continue
        # Device-specific runtimes append the model ("iOS-27-2-iPhone19-4"). They exist for form factors such as
        # the foldable iPhone Duo, whose inset screen lays the app out differently from the phone the snapshot
        # references were recorded on, so a standard runtime always wins over them.
        standard = len(parts) == len(version)
        for device in devices:
            if device["name"].startswith("Apple Watch" if platform == "watchOS" else "iPhone"):
                # Within a runtime prefer the reference model; a plain name sort would pick "iPhone Air" or "iPhone Duo".
                reference = device["name"] in SNAPSHOT_REFERENCE_MODELS
                # A watch whose paired iPhone no longer exists (its runtime was removed) can't reach the phone
                # xcodebuild talks to, so a watch with a usable pair beats one without.
                paired = phones.get(device["udid"]) in available
                candidates.append((
                    device["state"] == "Booted", paired, standard, version, reference, device["name"], device["udid"],
                ))
    if not candidates:
        sys.exit(f"Install a {platform} 26+ Simulator or set {setting}")
    booted, paired, *_, name, identifier = max(candidates)
    print(f"Simulator: {name} ({identifier})", flush=True)
    if paired:
        phone = available[phones[identifier]]
        print(f"Paired iPhone: {phone['name']} ({phone['udid']})", flush=True)
    elif platform == "watchOS":
        print("Paired iPhone: none (the watch runs unpaired)", flush=True)
    return f"platform={platform} Simulator,id={identifier}"


def boot_simulators(target, wait=True):
    """Boots the simulator in `target`. On CI a watch is unpaired from its iPhone first (see unpair_watch) and runs
    alone. Elsewhere a paired watch keeps its pair, and its iPhone boots first, because xcodebuild drives a paired
    watch through the phone (installs the companion app, waits on its lockdown service), so a shut-down phone makes
    the run hang until timeout. With wait=False it returns once booting has started, so the boot overlaps a build
    or download; a later wait=True call joins it. Does nothing if `target` names no simulator id."""
    if ",id=" not in target:
        return
    identifier = target.rpartition(",id=")[2]
    listing = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "--json"], text=True))
    states = {device["udid"]: device["state"] for devices in listing["devices"].values() for device in devices}
    udids = [identifier]
    if target.startswith("platform=watchOS"):
        alone = os.environ.get("GITHUB_ACTIONS") == "true" and unpair_watch(identifier)
        phone = paired_phones().get(identifier)
        if not alone and phone in states:
            udids.insert(0, phone)
    for udid in udids:
        if states.get(udid) == "Shutdown":
            run("xcrun", "simctl", "boot", udid)
        if wait:
            run("xcrun", "simctl", "bootstatus", udid, "-b", timeout=BOOT_TIMEOUT)


MAIN_THREAD_CHECKER = "/usr/lib/libMainThreadChecker.dylib"


def resolve_xctestrun(path, pattern="FeedHouse_*.xctestrun"):
    """The .xctestrun file for `path`: the file itself, or the one file matching `pattern` in a Products folder
    (`FeedHouse_*` is the iPhone scheme's, `FeedHouseWatch_*` the Watch scheme's)."""
    path = path.resolve()
    if not path.is_dir():
        return path
    found = sorted(path.glob(pattern))
    if len(found) != 1:
        sys.exit(f"Expected one {pattern} in {path}, found {len(found)}")
    return found[0]


def simulator_runtime_root(identifier):
    """The RuntimeRoot folder of the runtime the simulator `identifier` belongs to, or None."""
    devices = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "--json"], text=True))["devices"]
    runtime = next((name for name, group in devices.items() if any(item["udid"] == identifier for item in group)), None)
    runtimes = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "--json"], text=True))
    return next((item["runtimeRoot"] for item in runtimes["runtimes"]
                 if item["identifier"] == runtime and item.get("runtimeRoot")), None)


def portable_xctestrun(xctestrun, target):
    """Returns an .xctestrun this machine can run. build-for-testing writes the absolute path of the simulator
    runtime's libMainThreadChecker.dylib into it; runtimes are mounted at a per-machine path, so a file built on
    another runner points at a folder that doesn't exist here. Such paths are repointed at this machine's runtime in
    a copy next to the original (its __TESTROOT__ is the folder it sits in); a file that needs no change is used as is."""
    identifier = target.rpartition(",id=")[2] if ",id=" in target else None
    root = None
    changed = False

    def repoint(node):
        nonlocal root, changed
        if isinstance(node, dict):
            return {key: repoint(value) for key, value in node.items()}
        if isinstance(node, list):
            return [repoint(value) for value in node]
        if not isinstance(node, str) or MAIN_THREAD_CHECKER not in node:
            return node
        parts = []
        for part in node.split(":"):
            if part.endswith(MAIN_THREAD_CHECKER) and not Path(part).exists() and identifier:
                root = root or simulator_runtime_root(identifier)
                if root:
                    part, changed = root + MAIN_THREAD_CHECKER, True
            parts.append(part)
        return ":".join(parts)

    plan = repoint(plistlib.loads(xctestrun.read_bytes()))
    if not changed:
        return xctestrun
    local = xctestrun.with_name(f"local-{xctestrun.name}")
    local.write_bytes(plistlib.dumps(plan))
    print(f"Repointed the Main Thread Checker path in {xctestrun.name} to {root}", flush=True)
    return local


def restart_watch_simulators(target):
    """Shuts down and reboots the watch in `target` and its paired iPhone; False if `target` names no simulator id."""
    identifier = target.rpartition(",id=")[2] if ",id=" in target else None
    if not identifier:
        return False
    phone = paired_phones().get(identifier)
    for udid in (identifier, phone):
        if udid:
            run("xcrun", "simctl", "shutdown", udid)
    for udid in (phone, identifier):
        if udid:
            boot_simulator(udid, booted=False)
    return True


def restart_simulator(target):
    """Shuts down and reboots the iPhone simulator in `target`; False if `target` names no simulator id."""
    identifier = target.rpartition(",id=")[2] if ",id=" in target else None
    if not identifier:
        return False
    run("xcrun", "simctl", "shutdown", identifier)
    boot_simulator(identifier, booted=False)
    return True


# Messages xcodebuild prints when the test runner dies or stalls before running anything (hosted-simulator flakes).
RUNNER_START_FAILURES = ("hung before establishing connection", "never finished bootstrapping",
                         "crashed while preparing to run tests")


def runner_never_started(output):
    """True if no test case started (XCTest "Test Case '…' started", Swift Testing "Test case '…' started") and the
    output carries a known runner-start failure message, i.e. the failure is infrastructure, not a test."""
    started = re.search(r"^Test [Cc]ase '.*' started", output, re.MULTILINE)
    return not started and any(message in output for message in RUNNER_START_FAILURES)


def report_hang(bundle, output):
    """After a test command timed out: which simulators are booted, how far the tests got, and what the (partial)
    result bundle says, so a run whose log tail is lost still explains itself."""
    print(f"::error::The test command timed out; state follows ({bundle.name})", flush=True)
    print("+ xcrun simctl list devices booted", flush=True)
    try:
        print(subprocess.run(["xcrun", "simctl", "list", "devices", "booted"], cwd=ROOT, capture_output=True,
                             text=True, timeout=60).stdout, flush=True)
    except subprocess.TimeoutExpired:
        print("simctl list devices booted did not answer within 60 s", flush=True)
    report_crashes()
    cases = re.findall(r"^Test [Cc]ase '(.*)' (started|passed|failed)", output or "", re.MULTILINE)
    finished = {name: result for name, result in cases if result != "started"}
    unfinished = [name for name, result in cases if result == "started" and name not in finished]
    failed = [name for name, result in finished.items() if result == "failed"]
    print(f"Tests finished before the timeout: {len(finished)} ({len(failed)} failed: {', '.join(failed) or 'none'}); "
          f"still running: {', '.join(unfinished) or 'none'}", flush=True)
    if not bundle.exists():
        print(f"No result bundle at {bundle}", flush=True)
        return
    try:
        probe = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle)],
                               cwd=ROOT, capture_output=True, text=True, timeout=120)
        summary = json.loads(probe.stdout)
    except subprocess.TimeoutExpired:
        print("The partial result bundle could not be summarized within 120 s", flush=True)
        return
    except ValueError:
        print(f"The partial result bundle can't be summarized: {(probe.stderr or probe.stdout).strip()[:300]}", flush=True)
        return
    print("Result bundle: " + ", ".join(f"{key} {summary[key]}" for key in
                                         ("result", "totalTestCount", "passedTests", "failedTests", "skippedTests")
                                         if key in summary), flush=True)


def run_tests(args, bundle_stem, results, restart, timeout=900):
    """Runs an xcodebuild test command and returns the result bundle of the run that passed. If the runner never
    started any test, `restart()` reboots the simulators and the command is retried once on a fresh bundle
    (`<stem>1`, `<stem>2`). A failing test, or a second runner failure, exits with xcodebuild's exit code. `timeout`
    bounds both attempts together; a timeout is reported with report_hang() and raised."""
    deadline = time.monotonic() + timeout
    for attempt in (1, 2):
        bundle = results / f"{bundle_stem}{attempt}.xcresult"
        try:
            code, output = run_streaming(*args, "-resultBundlePath", bundle, timeout=max(1, deadline - time.monotonic()))
        except subprocess.TimeoutExpired as error:
            report_hang(bundle, error.output)
            raise
        if code == 0:
            return bundle
        if attempt == 2 or not runner_never_started(output) or not restart():
            print(f"::error::The test command failed with exit code {code}", flush=True)
            report_crashes()
            sys.exit(code or 1)
        print(f"{bundle_stem} test runner never started; retrying once on restarted simulators", flush=True)


def is_ours(source_url):
    """True for a source location in this repository. Unit tests built by another CI job carry that job's checkout
    path, so the repository's own folders count too."""
    return str(ROOT) in source_url or bool(re.search(r"/(?:Apps/(?:iOS|Shared)|Packages/FeedHouseCore|Tests/FeedHouse\w*)/",
                                                     source_url))


def check_runtime_warnings(bundle):
    """Fails on Main Thread Checker, SwiftUI and other runtime issues the run recorded. Unit tests run inside the
    app, so its issues land here; UI tests launch the app out of process, which doesn't report them."""
    summary = json.loads(subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle)], text=True))
    warnings = summary.get("runtimeWarnings") or []
    # Issues raised entirely inside system frames (e.g. CFNetwork's priority inversion behind stub URL protocols)
    # carry no source location; they're printed, but only issues located in this repository fail the run.
    ours = [warning for warning in warnings if is_ours(warning.get("sourceURL", ""))]
    for warning in warnings:
        print(f"runtime warning: {warning.get('message')} ({warning.get('sourceURL') or 'system frames'})", flush=True)
    if ours:
        sys.exit(f"{len(ours)} runtime warning(s) in this repository's code ({bundle.name})")


def prepare_cache():
    """Makes a restored DerivedData or SwiftPM cache usable. actions/checkout stamps every file with the checkout
    time, so a restored build would see all sources as modified and recompile everything; each tracked file gets the
    time of its last commit instead, so only files changed since the cached build look newer than its products. A
    cache restored onto a different volume has different inodes/device IDs; don't treat that as a change."""
    log = subprocess.run(["git", "-c", "core.quotepath=off", "log", "--format=@%ct", "--name-only", "--no-renames"],
                         cwd=ROOT, check=True, capture_output=True, text=True).stdout
    seen, stamp = set(), 0
    # Newest commit first: a file's first appearance is its last change.
    for line in log.splitlines():
        if line.startswith("@") and line[1:].isdigit():
            stamp = int(line[1:])
        elif line and line not in seen:
            seen.add(line)
            if (ROOT / line).is_file():
                os.utime(ROOT / line, (stamp, stamp), follow_symlinks=False)
    run("defaults", "write", "com.apple.dt.XCBuild", "IgnoreFileSystemDeviceInodeChanges", "-bool", "YES")


def ci_build_settings():
    """Extra build flags on GitHub Actions: a one-shot build never reads the index store, and nobody can approve
    package plugins or macros interactively."""
    if os.environ.get("GITHUB_ACTIONS") != "true":
        return []
    return ["COMPILER_INDEX_STORE_ENABLE=NO", "-skipPackagePluginValidation", "-skipMacroValidation"]


# What each --stage runs; "build" is the iPhone build-for-testing alone, "watch-build" the Watch one.
STAGES = {"quick": ["lint", "core"], "build": [], "unit": ["unit"], "ui": ["ui"], "watch-build": ["watch-build"],
          "watch": ["watch"], "release": ["release"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--checks", nargs="+", choices=["lint", "core", "unit", "ui", "watch", "release", "tsan"],
                        default=["lint", "core", "unit", "ui", "watch", "release"])
    parser.add_argument("--scope", nargs="+", choices=scopes(), type=lambda name: name[:1].upper() + name[1:],
                        help="run only these scope folders: every unit and UI test class in them "
                             "(instead of all unit tests and the UI smoke scenarios); "
                             "defaults --checks to unit ui")
    parser.add_argument("--changed", nargs="?", const="origin/main", metavar="BASE",
                        help="pick checks and scopes from files changed since BASE (default origin/main), "
                             "including uncommitted ones")
    parser.add_argument("--stage", choices=STAGES, help="run one CI stage instead of --checks")
    parser.add_argument("--shard", type=parse_shard, metavar="K/N",
                        help="with the ui or watch check: only the K-th of N groups of UI tests or Watch UI test "
                             "classes, balanced by duration")
    parser.add_argument("--xctestrun", type=Path, metavar="PATH",
                        help="with unit/ui/watch: run prebuilt products (a Products folder or its "
                             "FeedHouse_*.xctestrun / FeedHouseWatch_*.xctestrun) without xcodegen or a build")
    parser.add_argument("--boot", choices=["ios", "watchos"],
                        help="start booting the simulator the tests will use, then exit")
    parser.add_argument("--prepare-cache", action="store_true",
                        help="restore file mtimes from git and ignore inode changes, for a restored build cache")
    parser.add_argument("--collect-crashes", action="store_true",
                        help="copy this Mac's and every simulator's crash reports, plus simulator and installed-app "
                             "state, into .build/Validation/crashes, then exit (CI runs it after a failed test step)")
    options = parser.parse_args()
    if options.prepare_cache:
        prepare_cache()
        return
    if options.collect_crashes:
        collect_crashes(COLLECTED_CRASHES)
        return
    if options.boot:
        boot_simulators(destination("watchOS" if options.boot == "watchos" else "iOS"), wait=False)
        return
    if options.stage:
        if "--checks" in sys.argv or options.changed:
            parser.error("--stage replaces --checks and --changed")
        options.checks = STAGES[options.stage]
    if options.changed:
        options.checks, changed_scopes = changed_checks(options.changed)
        options.scope = options.scope or changed_scopes
        print(f"Changed files select checks {sorted(options.checks)}, scopes {options.scope or 'all'}", flush=True)
        if options.scope is None and "ui" in options.checks:
            options.scope = scopes()
    if options.scope and "--checks" not in sys.argv and not options.changed and not options.stage:
        options.checks = ["unit", "ui"]
    checks = set(options.checks)
    build_only = options.stage == "build"
    prebuilt = options.xctestrun is not None
    if prebuilt and (checks - {"unit", "ui", "watch"} or build_only):
        parser.error("--xctestrun only runs the unit, ui and watch checks (use --stage unit, ui or watch)")
    if options.shard and len(checks & {"ui", "watch"}) != 1:
        parser.error("--shard splits the ui check or the watch check, one at a time")
    unit_tests = ["FeedHouseTests"]
    ui_tests = [f"FeedHouseUITests/{scenario}" for scenario in UI_SCENARIOS]
    if options.scope:
        unit_tests = [f"FeedHouseTests/{name}" for name in scoped_classes("FeedHouseTests", options.scope)]
        ui_tests = [f"FeedHouseUITests/{name}" for name in scoped_classes("FeedHouseUITests", options.scope)]
        if not unit_tests:
            checks.discard("unit")
        if not ui_tests:
            checks.discard("ui")
    watch_tests = watch_ui_tests() if "watch" in checks else []
    if options.shard and "ui" in checks:
        ui_tests = shard_tests(ui_tests, options.shard)
        print(f"UI shard {options.shard[0]}/{options.shard[1]}: {', '.join(ui_tests) or 'nothing'}", flush=True)
        if not ui_tests:
            checks.discard("ui")
    if options.shard and "watch" in checks:
        unmeasured = [test for test in watch_tests if test.partition("/")[2] not in WATCH_CLASS_SECONDS]
        if unmeasured:
            print(f"No measured duration (counted as {DEFAULT_WATCH_SECONDS} s): {', '.join(unmeasured)}", flush=True)
        watch_tests = shard_tests(watch_tests, options.shard, WATCH_CLASS_SECONDS, DEFAULT_WATCH_SECONDS)
        print(f"Watch shard {options.shard[0]}/{options.shard[1]}: {', '.join(watch_tests) or 'nothing'}", flush=True)
        if not watch_tests:
            checks.discard("watch")
    if "lint" in checks:
        run("swiftlint", "lint", "--strict", "--config", ROOT / ".swiftlint.yml")
    if "core" in checks:
        run("swift", "test", "--package-path", "Packages/FeedHouseCore")
    if not (checks.intersection({"unit", "ui", "watch", "watch-build", "release", "tsan"}) or build_only):
        return

    if not prebuilt:
        signing = ROOT / "Config/Signing.xcconfig"
        if not signing.exists():
            shutil.copyfile(ROOT / "Config/Signing.xcconfig.example", signing)
        run("xcodegen", "generate")
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
    results = ROOT / ".build/Validation" / stamp
    results.mkdir(parents=True)
    derived = ROOT / ".build/ValidationDerived"
    common = ["-project", "FeedHouse.xcodeproj", "-scheme", "FeedHouse",
              "-derivedDataPath", derived, "CODE_SIGNING_ALLOWED=NO", *ci_build_settings()]
    if build_only or checks.intersection({"unit", "ui", "tsan"}):
        target = destination()
        # The allowance is the per-test hang guard. It is a default, not a cap (-maximum-…), so a journey that is
        # long by design can raise its own `executionTimeAllowance` instead of lifting the limit for every test.
        allowance = str(test_allowance())
        testing = ["-destination", target, "-parallel-testing-enabled", "NO",
                   "-collect-test-diagnostics", "never", "-test-timeouts-enabled", "YES",
                   "-default-test-execution-time-allowance", allowance]
        # Scoped UI runs use cloned simulators in parallel; each launch resets its own fixture state. The
        # smoke scenarios stay serial: they take minutes anyway, and a loaded machine slows every UI step.
        workers = os.environ.get("FEEDHOUSE_UI_TEST_WORKERS", "3" if options.scope else "1")
        ui_testing = [*testing[:2], "-parallel-testing-enabled", "YES" if workers != "1" else "NO",
                      "-parallel-testing-worker-count", workers, *testing[4:]]
        # One build serves unit and UI tests. Compiling is bounded by BUILD_TIMEOUT; each test run has its own
        # whole-command timeout, so a cold CI build can't eat the budget of (or be mistaken for) a stuck test.
        # The simulator boots while the build compiles; a build-only stage never needs it.
        if not prebuilt and checks.intersection({"unit", "ui"}):
            boot_simulators(target, wait=False)
        if not prebuilt:
            run("xcodebuild", "build-for-testing", *common, "-destination", target, timeout=BUILD_TIMEOUT)
        if checks.intersection({"unit", "ui", "tsan"}):
            boot_simulators(target, wait=True)
        test_base = ["xcodebuild", "test-without-building",
                     *(["-xctestrun", portable_xctestrun(resolve_xctestrun(options.xctestrun), target)]
                       if prebuilt else common)]
        restart_phone = lambda: restart_simulator(target)
        if "unit" in checks:
            bundle = run_tests([*test_base, *testing, *(f"-only-testing:{test}" for test in unit_tests)],
                               "Unit", results, restart_phone, timeout=UNIT_TEST_TIMEOUT)
            check_runtime_warnings(bundle)
        if "ui" in checks:
            run_tests([*test_base, *ui_testing, *(f"-only-testing:{test}" for test in ui_tests)],
                      "UI", results, restart_phone, timeout=UI_TEST_TIMEOUT)
        if "tsan" in checks:
            # Instrumented build in its own derived data, so ordinary runs don't rebuild after it.
            bundle = run_tests(["xcodebuild", "test", *common[:4], "-derivedDataPath", ROOT / ".build/ValidationTSan",
                                "CODE_SIGNING_ALLOWED=NO", *testing, "-enableThreadSanitizer", "YES",
                                *(f"-only-testing:{test}" for test in unit_tests)],
                               "TSan", results, restart_phone, timeout=BUILD_TIMEOUT)
            check_runtime_warnings(bundle)
    if checks.intersection({"watch", "watch-build"}):
        target = destination("watchOS")
        watch = ["-project", "FeedHouse.xcodeproj", "-scheme", "FeedHouseWatch",
                 "-derivedDataPath", derived, "CODE_SIGNING_ALLOWED=NO", *ci_build_settings(), "-destination", target]
        if "watch" in checks and not prebuilt:
            boot_simulators(target, wait=False)
        if not prebuilt:
            run("xcodebuild", "build-for-testing", *watch, timeout=WATCH_BUILD_TIMEOUT)
        if "watch" in checks:
            boot_simulators(target, wait=True)
            xctestrun = resolve_xctestrun(options.xctestrun, "FeedHouseWatch_*.xctestrun") if prebuilt else None
            watch_base = ["xcodebuild", "test-without-building",
                          *(["-xctestrun", portable_xctestrun(xctestrun, target), "-destination", target]
                            if prebuilt else watch)]
            run_tests([*watch_base, "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
                       "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", str(test_allowance()),
                       *(f"-only-testing:{test}" for test in watch_tests)],
                      "WatchUI", results, lambda: restart_watch_simulators(target), timeout=WATCH_TEST_TIMEOUT)
    if "release" in checks:
        run("xcodebuild", "build", *common, "-configuration", "Release",
            "-destination", "generic/platform=iOS Simulator",
            "-resultBundlePath", results / "Release.xcresult", timeout=BUILD_TIMEOUT)
    print(f"Validation artifacts: {results}", flush=True)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
    except subprocess.TimeoutExpired as error:
        sys.exit(f"Validation command timed out after {error.timeout}s: {error.cmd}")
