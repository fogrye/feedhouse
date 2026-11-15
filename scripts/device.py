#!/usr/bin/env python3
"""Build, test, seed and profile FeedHouse QA on a physical iPhone, beside the listener's own app.

QA builds use the bundle ID xyz.kuvshynov.FeedHouse.qa (and .qa.watchkitapp), so fixture launches, UI tests
and experiments never touch xyz.kuvshynov.FeedHouse's library, settings or keychain. The listener's app is
only ever read (seed-library). Needs to run outside the agent sandbox (CoreDevice and Instruments use XPC).

  build [--release]        build and install QA on the phone (and its watch app)
  test [--release] CLASS[/test] ...
                           run UI tests on the phone against QA: Debug with fixtures, or Release on the real
                           library (RealLibraryPerformanceUITests)
  seed-library             copy the listener's library into QA, for real-scale profiling
  pull                     copy QA's container to artifacts/ (diagnostics log, crash reports, store)
  trace TEMPLATE [SECONDS] launch QA under Instruments, record, list the trace's tables and report it
  report TRACE             hangs, hitches and SwiftUI updates per view; exits 1 over budget (hang >= 250 ms)
"""

from collections import Counter
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ElementTree

ROOT = Path(__file__).resolve().parents[1]
QA = "xyz.kuvshynov.FeedHouse.qa"
LISTENER = "xyz.kuvshynov.FeedHouse"
STORE = "Library/Application Support/Library.store"
DERIVED = ROOT / ".build/DeviceDerived"
# QA has no iCloud. An empty CODE_SIGN_ENTITLEMENTS no longer keeps Xcode 27's automatic signing from asking for the
# iCloud container of Apps/iOS/FeedHouse/Supporting/FeedHouse.entitlements, so QA signs with its own entitlements file:
# just the App Group its widgets read.
QA_ENTITLEMENTS = ROOT / ".build/Device/qa.entitlements"
QA_SETTINGS = [f"FEEDHOUSE_BUNDLE_ID={QA}", "INFOPLIST_KEY_CFBundleDisplayName=FeedHouse QA",
               f"FEEDHOUSE_ICLOUD_ENTITLEMENTS={QA_ENTITLEMENTS}", "FEEDHOUSE_APP_ICON=AppIconQA"]


def run(*args, **kwargs):
    print("+", " ".join(str(arg) for arg in args), flush=True)
    return subprocess.run([str(arg) for arg in args], cwd=ROOT, check=True, **kwargs)


def device():
    """FEEDHOUSE_DEVICE, else the first paired physical iPhone."""
    if os.environ.get("FEEDHOUSE_DEVICE"):
        return os.environ["FEEDHOUSE_DEVICE"]
    with tempfile.NamedTemporaryFile(suffix=".json") as output:
        subprocess.run(["xcrun", "devicectl", "list", "devices", "--json-output", output.name],
                       check=True, capture_output=True)
        devices = json.load(open(output.name))["result"]["devices"]
    for entry in devices:
        hardware = entry.get("hardwareProperties", {})
        if hardware.get("platform") == "iOS" and hardware.get("reality") == "physical":
            return hardware["udid"]
    sys.exit("No paired iPhone; connect one or set FEEDHOUSE_DEVICE")


def xcodebuild(action, udid, configuration="Debug", extra=(), scheme="FeedHouse"):
    run("xcodegen", "generate", "--quiet")
    QA_ENTITLEMENTS.parent.mkdir(parents=True, exist_ok=True)
    QA_ENTITLEMENTS.write_text('<?xml version="1.0" encoding="UTF-8"?>\n'
                               '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
                               '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
                               '<plist version="1.0"><dict><key>com.apple.security.application-groups</key>'
                               f'<array><string>group.{QA}</string></array></dict></plist>\n')
    run("xcodebuild", action, "-project", "FeedHouse.xcodeproj", "-scheme", scheme,
        "-configuration", configuration, "-destination", f"id={udid}", "-derivedDataPath", DERIVED,
        "-allowProvisioningUpdates", *QA_SETTINGS, *extra)


def copy(direction, udid, bundle, source, destination, check=True):
    print(f"+ devicectl copy {direction} {bundle}: {source} -> {destination}", flush=True)
    return subprocess.run(["xcrun", "devicectl", "device", "copy", direction, "--device", udid,
                           "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                           "--source", str(source), "--destination", str(destination)],
                          cwd=ROOT, check=check, capture_output=not check).returncode == 0


def devicectl_json(*args):
    with tempfile.NamedTemporaryFile(suffix=".json") as output:
        subprocess.run(["xcrun", "devicectl", *args, "--json-output", output.name], check=True, capture_output=True)
        return json.load(open(output.name))["result"]


def qa_pid(udid):
    """The running QA app's PID. Matched by its install path, never by name: the listener's process is also "FeedHouse"."""
    apps = devicectl_json("device", "info", "apps", "--device", udid, "--bundle-id", QA)["apps"]
    if not apps:
        sys.exit(f"{QA} isn't installed; run `scripts/device.py build` first")
    install = apps[0]["url"]
    processes = devicectl_json("device", "info", "processes", "--device", udid)["runningProcesses"]
    return next((process["processIdentifier"] for process in processes
                 if process.get("executable", "").startswith(install)), None)


def terminate_qa(udid):
    pid = qa_pid(udid)
    if pid:
        run("xcrun", "devicectl", "device", "process", "terminate", "--device", udid, "--pid", pid)


def export_rows(trace, schema):
    """A table of an Instruments trace as dicts of column mnemonic -> (value, display). Exports repeat a value
    once with an `id` and refer back to it with `ref`."""
    with tempfile.NamedTemporaryFile(suffix=".xml") as output:
        subprocess.run(["xcrun", "xctrace", "export", "--input", str(trace), "--output", output.name, "--xpath",
                        f'/trace-toc/run[@number="1"]/data/table[@schema="{schema}"]'], check=True, capture_output=True)
        root = ElementTree.parse(output.name).getroot()
    columns = [column.findtext("mnemonic") for column in root.iter("col")]
    seen, rows = {}, []
    for row in root.iter("row"):
        values = {}
        for column, cell in zip(columns, row):
            if "ref" in cell.attrib:
                cell = seen[cell.attrib["ref"]]
            for element in cell.iter():
                if "id" in element.attrib:
                    seen[element.attrib["id"]] = element
            values[column] = (cell.text, cell.attrib.get("fmt", cell.text))
        rows.append(values)
    return rows


def report(trace):
    hangs = export_rows(trace, "potential-hangs")
    hitches = export_rows(trace, "hitches")
    updates = export_rows(trace, "swiftui-updates")
    milliseconds = lambda row: int(row["duration"][0] or 0) / 1_000_000
    print(f"Hangs: {len(hangs)}" + "".join(f"\n  {row['start'][1]}  {milliseconds(row):.0f} ms  {row['hang-type'][1]}"
                                         for row in sorted(hangs, key=milliseconds, reverse=True)[:10]))
    print(f"Hitches: {len(hitches)}, {sum(map(milliseconds, hitches)):.0f} ms in total"
          + "".join(f"\n  {row['start'][1]}  {milliseconds(row):.0f} ms  {row['narrative-description'][1] or ''}"
                    for row in sorted(hitches, key=milliseconds, reverse=True)[:10]))
    # The app's own views are what's actionable; SwiftUI's internal layout types dominate the raw count.
    views = Counter(row["view-name"][1] or row["description"][1] for row in updates
                    if (row["module"][1] or "").startswith("FeedHouse"))
    print(f"SwiftUI updates: {len(updates)}, {sum(views.values())} in FeedHouse's views"
          + "".join(f"\n  {count:6}  {name}" for name, count in views.most_common(25)))
    over = [row for row in hangs if milliseconds(row) >= 250]
    if over:
        sys.exit(f"Over budget: {len(over)} hang(s) of 250 ms or more")


def main():
    if len(sys.argv) < 2 or sys.argv[1] in ("-h", "--help"):
        sys.exit(__doc__)
    command, arguments, udid = sys.argv[1], sys.argv[2:], device()
    if command == "build":
        configuration = "Release" if "--release" in arguments else "Debug"
        xcodebuild("build", udid, configuration)
        app = DERIVED / f"Build/Products/{configuration}-iphoneos/FeedHouse.app"
        run("xcrun", "devicectl", "device", "install", "app", "--device", udid, app)
    elif command == "test":
        server = os.environ.get("FEEDHOUSE_REAL_SERVER_URL")
        key_file = ROOT / "Tests/RealServer/.api-key"
        if server and key_file.exists():
            # xcodebuild hands TEST_RUNNER_<VAR> to the test runner as <VAR>.
            os.environ["TEST_RUNNER_FEEDHOUSE_REAL_SERVER_URL"] = server
            os.environ["TEST_RUNNER_FEEDHOUSE_REAL_SERVER_API_KEY"] = key_file.read_text().strip()
        release = "--release" in arguments
        if release:
            os.environ["TEST_RUNNER_FEEDHOUSE_REAL_LIBRARY"] = "1"
        stamp = time.strftime("%Y%m%dT%H%M%S")
        xcodebuild("test", udid, "Release" if release else "Debug", scheme="FeedHouseRelease" if release else "FeedHouse",
                   extra=[*(f"-only-testing:FeedHouseUITests/{name}" for name in arguments if name != "--release"),
                          "-resultBundlePath", ROOT / f".build/Device/{stamp}.xcresult"])
    elif command == "seed-library":
        # Read-only on the listener's app: copy its store out, then into QA's container.
        local = ROOT / ".build/Device/library"
        local.mkdir(parents=True, exist_ok=True)
        for suffix in ("-wal", "-shm"):
            (local / f"Library.store{suffix}").unlink(missing_ok=True)
        copy("from", udid, LISTENER, STORE, local / "Library.store")
        # SQLite leaves no -wal/-shm after a clean close; copy them only when present.
        copied = [suffix for suffix in ("-wal", "-shm")
                  if copy("from", udid, LISTENER, STORE + suffix, local / f"Library.store{suffix}", check=False)]
        terminate_qa(udid)
        for suffix in ("", *copied):
            copy("to", udid, QA, local / f"Library.store{suffix}", STORE + suffix)
    elif command == "pull":
        destination = ROOT / f"artifacts/qa-{time.strftime('%Y%m%d-%H%M%S')}"
        copy("from", udid, QA, "/", destination)
    elif command == "trace":
        template = arguments[0] if arguments else "SwiftUI"
        seconds = arguments[1] if len(arguments) > 1 else "60"
        output = ROOT / f".build/Traces/{template.replace(' ', '-')}-{time.strftime('%Y%m%dT%H%M%S')}.trace"
        output.parent.mkdir(parents=True, exist_ok=True)
        # Instruments launches QA itself (verified on a cable; attaching to a running app is untested, and over
        # Wi-Fi neither launch nor attach reached the app).
        run("xcrun", "xctrace", "record", "--device", udid, "--template", template, "--time-limit", f"{seconds}s",
            "--output", output, "--launch", "--", QA)
        run("xcrun", "xctrace", "export", "--input", output, "--toc", "--output", output.with_suffix(".toc.xml"))
        print(output.with_suffix(".toc.xml"))
        report(output)
    elif command == "report":
        report(Path(arguments[0]))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
