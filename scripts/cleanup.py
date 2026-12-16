#!/usr/bin/env python3
"""Delete what a build, test, probe or publish session leaves behind, then report free disk.

Always removed:
  .build/Results/*            result bundles not written in the last 15 minutes (another session may be testing)
  .build/Device               QA's copied library and entitlements (device.py recreates them)
  .build/Validation           validate.py's per-run logs and artifacts
  Tests/**/ZZ*.swift          throwaway probe tests; the project is regenerated when one goes
  scripts/__pycache__, .mobilebuildmcp
  /tmp/feedhouse              scratch screenshots, recordings and logs (put yours here)
  /tmp/fh<N>                  temporary TestFlight archives and export plists

  --devices          also uninstall FeedHouse QA from the paired iPhone and Apple Watch
  --derived          also delete .build/ValidationDerived, .build/ValidationTSan, .build/DeviceDerived and
                     .build/core-build (FeedHouseCore's `swift test` scratch); the next build is a cold one
  --traces           also delete .build/Traces, the Instruments recordings `device.py trace` writes
  --archives         also delete "FeedHouse build <N>.xcarchive" from Xcode's Archives, where a failed export
                     leaves them for an Organizer upload; only once that build is on TestFlight
  --result NAME ...  only delete .build/Results/NAME.xcresult and exit, to rerun that scenario (nothing else)
  --pull NAME ...    only delete artifacts/NAME, a qa-<stamp> folder `device.py pull` wrote, and exit; ask the
                     listener first, since it holds a copy of their library

Never touched otherwise: artifacts/, .build/LocalFirstMigrationBaseline, other worktrees, simulators.
"""

import json
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
QA = "xyz.kuvshynov.FeedHouse.qa"
SCRATCH = Path("/tmp/feedhouse")


def remove(path):
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    elif path.exists() or path.is_symlink():
        path.unlink()
    else:
        return
    print("removed", path)


def physical_devices():
    """(platform, udid) for each paired physical device."""
    with tempfile.NamedTemporaryFile(suffix=".json") as output:
        subprocess.run(["xcrun", "devicectl", "list", "devices", "--json-output", output.name],
                       check=True, capture_output=True)
        devices = json.load(open(output.name))["result"]["devices"]
    for entry in devices:
        hardware = entry.get("hardwareProperties", {})
        if hardware.get("reality") == "physical":
            yield hardware.get("platform"), hardware["udid"]


def uninstall_qa():
    bundles = {"iOS": QA, "watchOS": f"{QA}.watchkitapp"}
    for platform, udid in physical_devices():
        if platform not in bundles:
            continue
        result = subprocess.run(["xcrun", "devicectl", "device", "uninstall", "app", "--device", udid,
                                 bundles[platform]], capture_output=True, text=True)
        status = "uninstalled" if result.returncode == 0 else "not removed (offline or not installed)"
        print(f"{bundles[platform]} on {platform} {udid}: {status}")


def main(args):
    if args[:1] == ["--result"]:
        names = args[1:]
        if not names or any("/" in name or name.startswith(".") for name in names):
            sys.exit(__doc__)
        for name in names:
            remove(ROOT / ".build/Results" / f"{name.removesuffix('.xcresult')}.xcresult")
        return
    if args[:1] == ["--pull"]:
        names = args[1:]
        if not names or any(not name.startswith("qa-") or "/" in name for name in names):
            sys.exit(__doc__)
        for name in names:
            remove(ROOT / "artifacts" / name)
        return

    unknown = set(args) - {"--devices", "--derived", "--archives", "--traces"}
    if unknown:
        sys.exit(__doc__)

    cutoff = time.time() - 15 * 60
    for bundle in (ROOT / ".build/Results").glob("*"):
        if bundle.stat().st_mtime < cutoff:
            remove(bundle)
        else:
            print("kept (written in the last 15 minutes)", bundle)
    remove(ROOT / ".build/Device")
    remove(ROOT / ".build/Validation")
    remove(ROOT / "scripts/__pycache__")
    remove(ROOT / ".mobilebuildmcp")
    remove(SCRATCH)
    for archive in Path("/tmp").glob("fh[0-9]*"):
        remove(archive)

    probes = list((ROOT / "Tests").rglob("ZZ*.swift"))
    for probe in probes:
        remove(probe)
    if probes:
        subprocess.run([shutil.which("xcodegen") or "/opt/homebrew/bin/xcodegen", "generate", "--quiet"],
                       cwd=ROOT, check=True)

    if "--derived" in args:
        remove(ROOT / ".build/ValidationDerived")
        remove(ROOT / ".build/ValidationTSan")
        remove(ROOT / ".build/DeviceDerived")
        remove(ROOT / ".build/core-build")
    if "--traces" in args:
        remove(ROOT / ".build/Traces")
    if "--archives" in args:
        organizer = Path.home() / "Library/Developer/Xcode/Archives"
        for archive in organizer.glob("*/FeedHouse build [0-9]*.xcarchive"):
            remove(archive)
            if not any(archive.parent.iterdir()):
                archive.parent.rmdir()
    if "--devices" in args:
        uninstall_qa()

    usage = shutil.disk_usage("/")
    print(f"free disk: {usage.free / 1e9:.0f} GB")


if __name__ == "__main__":
    main(sys.argv[1:])
