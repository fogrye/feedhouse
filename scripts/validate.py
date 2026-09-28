#!/usr/bin/env python3
"""Run the same safety, unit, UI smoke, and Release checks locally and in CI."""

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
UI_SCENARIOS = [
    "AddPodcastUITests/testFollowingPreviewOpensDetailAndBackRetainsQuery",
    "AddPodcastUITests/testRSSSearchShowsResultBeforeOpeningPreview",
    "AppShellUITests/testPlayerAndLibraryNavigationSurviveTabSwitch",
    "DownloadsUITests/testDownloadsRetryAndStorageRecovery",
    "PlayerUITests/testExpandedPlayerPlayPauseTransitions",
    "PlayerUITests/testPlayerChapterPickerSelectsAChapterAndSeeksPlayback",
    "GPodderProtocolUITests/testNextcloudDetailPullAndPlaybackBoundaryPost",
]


def run(*args, timeout=900):
    print("+", " ".join(str(arg) for arg in args), flush=True)
    subprocess.run([str(arg) for arg in args], cwd=ROOT, check=True, timeout=timeout)


def destination(platform="iOS"):
    setting = "PODKNOT_WATCH_TEST_DESTINATION" if platform == "watchOS" else "PODKNOT_TEST_DESTINATION"
    configured = os.environ.get(setting)
    if configured:
        return configured
    listing = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "--json"], text=True
    ))
    candidates = []
    for runtime, devices in listing["devices"].items():
        prefix = f".{platform}-"
        if prefix not in runtime:
            continue
        version = tuple(int(part) for part in runtime.split(prefix, 1)[1].split("-"))
        if version < (26,):
            continue
        for device in devices:
            if device["name"].startswith("Apple Watch" if platform == "watchOS" else "iPhone"):
                candidates.append((device["state"] == "Booted", version, device["name"], device["udid"]))
    if not candidates:
        sys.exit(f"Install a {platform} 26+ Simulator or set {setting}")
    booted, _, _, identifier = max(candidates)
    if not booted:
        run("xcrun", "simctl", "boot", identifier)
    run("xcrun", "simctl", "bootstatus", identifier, "-b")
    return f"platform={platform} Simulator,id={identifier}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checks", nargs="+", choices=["lint", "core", "unit", "ui", "watch", "release"],
                        default=["lint", "core", "unit", "ui", "watch", "release"])
    options = parser.parse_args()
    checks = set(options.checks)
    if "lint" in checks:
        run("swiftlint", "lint", "--strict", "--config", ROOT / ".swiftlint.yml")
    if "core" in checks:
        run("swift", "test", "--package-path", "Packages/PodKnotCore")
    if not checks.intersection({"unit", "ui", "watch", "release"}):
        return

    signing = ROOT / "Config/Signing.xcconfig"
    if not signing.exists():
        shutil.copyfile(ROOT / "Config/Signing.xcconfig.example", signing)
    run("xcodegen", "generate")
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
    results = ROOT / ".build/Validation" / stamp
    results.mkdir(parents=True)
    derived = ROOT / ".build/ValidationDerived"
    common = ["-project", "PodKnot.xcodeproj", "-scheme", "PodKnot",
              "-derivedDataPath", derived, "CODE_SIGNING_ALLOWED=NO"]
    if checks.intersection({"unit", "ui"}):
        target = destination()
        testing = ["-destination", target, "-parallel-testing-enabled", "NO",
                   "-collect-test-diagnostics", "never", "-test-timeouts-enabled", "YES",
                   "-maximum-test-execution-time-allowance", "120"]
        if "unit" in checks:
            run("xcodebuild", "test", *common, *testing, "-only-testing:PodKnotTests",
                "-resultBundlePath", results / "Unit.xcresult")
        elif "ui" in checks:
            run("xcodebuild", "build-for-testing", *common, "-destination", target)
        if "ui" in checks:
            run("xcodebuild", "test-without-building", *common, *testing,
                *(f"-only-testing:PodKnotUITests/{scenario}" for scenario in UI_SCENARIOS),
                "-resultBundlePath", results / "UI.xcresult")
    if "watch" in checks:
        run("xcodebuild", "test", "-project", "PodKnot.xcodeproj", "-scheme", "PodKnotWatch",
            "-derivedDataPath", derived, "CODE_SIGNING_ALLOWED=NO",
            "-destination", destination("watchOS"), "-parallel-testing-enabled", "NO",
            "-collect-test-diagnostics", "never", "-test-timeouts-enabled", "YES",
            "-maximum-test-execution-time-allowance", "180",
            "-resultBundlePath", results / "WatchUI.xcresult")
    if "release" in checks:
        run("xcodebuild", "build", *common, "-configuration", "Release",
            "-destination", "generic/platform=iOS Simulator",
            "-resultBundlePath", results / "Release.xcresult")
    print(f"Validation artifacts: {results}", flush=True)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
    except subprocess.TimeoutExpired as error:
        sys.exit(f"Validation command timed out after {error.timeout}s: {error.cmd}")
