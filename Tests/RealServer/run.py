#!/usr/bin/env python3
"""Run the opt-in iOS UI test against an already running goPodder instance.

Start Tests/RealServer/compose.yml, create an admin and API key in the web UI,
then set PODKNOT_REAL_SERVER_API_KEY and (optionally) PODKNOT_REAL_SERVER_URL.
The API key provisions/deletes a fresh sync login for each test run.
"""

import glob
import json
import os
import plistlib
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SERVER = os.environ.get("PODKNOT_REAL_SERVER_URL", "http://127.0.0.1:8080")
KEY = os.environ.get("PODKNOT_REAL_SERVER_API_KEY")
DESTINATION = os.environ.get("PODKNOT_TEST_DESTINATION")
DERIVED = Path(os.environ.get("PODKNOT_TEST_DERIVED_DATA", "/tmp/podknot-real-server-derived-data"))


def run(*args):
    subprocess.run(args, cwd=ROOT, check=True)


def destination():
    if DESTINATION:
        return DESTINATION
    devices = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "booted", "-j"]))
    for runtime in devices["devices"].values():
        for device in runtime:
            if device["state"] == "Booted" and device["name"].startswith("iPhone"):
                return f"platform=iOS Simulator,id={device['udid']}"
    sys.exit("Boot an iPhone Simulator or set PODKNOT_TEST_DESTINATION")

def main():
    if not KEY:
        sys.exit("Set PODKNOT_REAL_SERVER_API_KEY (Account > API Keys in the local goPodder UI)")
    target = destination()
    try:
        run("xcodegen", "generate")
        run(
            "xcodebuild", "build-for-testing", "-project", "PodKnot.xcodeproj",
            "-scheme", "PodKnot", "-destination", target,
            "-derivedDataPath", str(DERIVED), "-quiet",
        )
        candidates = glob.glob(str(DERIVED / "Build/Products/*.xctestrun"))
        if len(candidates) != 1:
            sys.exit(f"Expected one .xctestrun file; found {candidates}")
        original = Path(candidates[0])
        with original.open("rb") as source:
            config = plistlib.load(source)
        config["PodKnotUITests"]["EnvironmentVariables"].update({
            "PODKNOT_REAL_SERVER_URL": SERVER,
            "PODKNOT_REAL_SERVER_API_KEY": KEY,
        })
        configured = original.with_name("PodKnot-real-server.xctestrun")
        try:
            with configured.open("wb") as output:
                plistlib.dump(config, output)
            run(
                "xcodebuild", "test-without-building", "-xctestrun", str(configured),
                "-destination", target, "-parallel-testing-enabled", "NO",
                "-only-testing:PodKnotUITests/RealGPodderServerUITests", "-quiet",
            )
        finally:
            configured.unlink(missing_ok=True)
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)


if __name__ == "__main__":
    main()
