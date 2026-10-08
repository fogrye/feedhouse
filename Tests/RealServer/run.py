#!/usr/bin/env python3
"""Run the opt-in iOS UI test against an already running goPodder instance.

Start Tests/RealServer/compose.yml, create an admin and API key in the web UI,
then set FEEDHOUSE_REAL_SERVER_API_KEY and (optionally) FEEDHOUSE_REAL_SERVER_URL.
The API key provisions/deletes a fresh sync login for each test run.
"""

import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from validate import destination  # noqa: E402

SERVER = os.environ.get("FEEDHOUSE_REAL_SERVER_URL", "http://127.0.0.1:8080")
KEY = os.environ.get("FEEDHOUSE_REAL_SERVER_API_KEY")
DERIVED = Path(os.environ.get("FEEDHOUSE_TEST_DERIVED_DATA", "/tmp/feedhouse-real-server-derived-data"))


def run(*args, env=None):
    subprocess.run(args, cwd=ROOT, check=True, env=env)


def main():
    if not KEY:
        sys.exit("Set FEEDHOUSE_REAL_SERVER_API_KEY (Account > API Keys in the local goPodder UI)")
    target = destination()
    try:
        run("xcodegen", "generate")
        # xcodebuild hands TEST_RUNNER_<VAR> to the test runner as <VAR>.
        run(
            "xcodebuild", "test", "-project", "FeedHouse.xcodeproj",
            "-scheme", "FeedHouse", "-destination", target,
            "-derivedDataPath", str(DERIVED), "-parallel-testing-enabled", "NO",
            "-only-testing:FeedHouseUITests/RealGPodderServerUITests", "-quiet",
            env={
                **os.environ,
                "TEST_RUNNER_FEEDHOUSE_REAL_SERVER_URL": SERVER,
                "TEST_RUNNER_FEEDHOUSE_REAL_SERVER_API_KEY": KEY,
            },
        )
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)


if __name__ == "__main__":
    main()
