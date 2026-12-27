#!/usr/bin/env python3
"""Check a direct 1.3.11 -> 2.0 upgrade on a new, booted, dedicated simulator."""
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from uuid import UUID

ROOT = Path(__file__).resolve().parents[1]
BASE = "3db9bda2966a4ef061082e1d12a13def7cd1bb1b"
APP = "com.zeronetspace.unlimited-imports"
DEVICE = "SealedPocket-20-PreFolders"
SCHEME = "ZeroNet-Space"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def run(*args, cwd=ROOT):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def check_device(device):
    listing = json.loads(run("xcrun", "simctl", "list", "devices", "--json"))["devices"]
    matches = [d for group in listing.values() for d in group if d["udid"] == device]
    require(len(matches) == 1 and matches[0]["name"] == DEVICE and matches[0]["state"] == "Booted",
            f"Boot a new {DEVICE} simulator first")
    listing = subprocess.check_output(["xcrun", "simctl", "listapps", device])
    apps = plistlib.loads(subprocess.check_output(
        ["plutil", "-convert", "xml1", "-o", "-", "--", "-"], input=listing
    ))
    require(APP not in apps, "Use a fresh simulator. Will not replace an existing app.")


def stage_previous(root):
    old = root / "previous"
    old.mkdir()
    archive = root / "previous.tar"
    run("git", "archive", "--output", archive, BASE, SCHEME, SCHEME + ".xcodeproj",
        SCHEME + "Tests", SCHEME + "UITests", "Products.storekit", "Resources")
    run("tar", "-xf", archive, "-C", old)
    tests = old / (SCHEME + "Tests")
    (tests / "Fixtures").mkdir(exist_ok=True)
    shutil.copy(ROOT / "scripts/SeedPreviousVault.swift", tests)
    shutil.copy(ROOT / tests.name / "ProtectionVaultSample.swift", tests)
    shutil.copy(ROOT / tests.name / "Fixtures/folder-sample.mp4", tests / "Fixtures")
    return old


def test(root, source, device, label, method):
    result = root / f"{label}.xcresult"
    derived = root / ("current-build" if source == ROOT else "previous-build")
    print(f"Running {label}", flush=True)
    with (root / f"{label}.log").open("w") as log:
        status = subprocess.run([
            "xcodebuild", "test", "-scheme", SCHEME, "-destination", f"platform=iOS Simulator,id={device}",
            "-derivedDataPath", derived, "-parallel-testing-enabled", "NO", "-jobs", "3",
            "-resultBundlePath", result, "-only-testing:" + SCHEME + method,
        ], cwd=source, stdout=log, stderr=subprocess.STDOUT)
    require(status.returncode == 0, f"See {root / (label + '.log')}")
    info = json.loads(run("xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result))
    require(info["passedTests"] == info["totalTestCount"] == 1, f"{label} did not pass exactly once")


def snapshot(device, previous):
    def container(area):
        return Path(run("xcrun", "simctl", "get_app_container", device, APP, area))

    info = plistlib.loads((container("app") / "Info.plist").read_bytes())
    expected = "1.3.11" if previous else "2.0"
    require(info["CFBundleShortVersionString"] == expected, "Unexpected installed version")
    data = container("data")
    files = (data / "Documents/EncryptedMedia").glob("*.encrypted")
    originals = {p.name: hashlib.sha256(p.read_bytes()).digest() for p in files}
    db = data / "Library/Application Support/default.store"
    connection = sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)
    try:
        rows = list(connection.execute("select ZID, ZTHUMBNAILDATA from ZMEDIAITEM"))
        notes = list(connection.execute("select ZID, ZENCRYPTEDDIARY from ZSECRETNOTE"))
        require(len(originals) == len(rows) == 5 and len(notes) == 1 and notes[0][1], "Incomplete vault")
        images = [preview for _, preview in rows if preview]
        prefix = b"\x89PNG" if previous else b"SPT\x01"
        require(len(images) == 2 and all(i.startswith(prefix) for i in images), "Incorrect thumbnail migration")
        for table in ("ZMEDIAITEM", "ZSECRETNOTE"):
            columns = {c[1] for c in connection.execute(f"pragma table_info({table})")}
            require(("ZFOLDERID" not in columns) == previous, "Unexpected folder schema")
            if not previous:
                require(connection.execute(f"select count(ZFOLDERID) from {table}").fetchone()[0] == 0,
                        "Some items moved out of the root library")
        if not previous:
            require(connection.execute("select sum(ZTHUMBNAILPROTECTED) from ZMEDIAITEM").fetchone()[0] == 2,
                    "Incorrect protected thumbnail count")
        return originals, sorted(key for key, _ in rows), notes
    finally:
        connection.close()


def main():
    if len(sys.argv) != 2:
        raise SystemExit(f"Usage: python3 {Path(__file__).name} <fresh simulator UUID>")
    device = str(UUID(sys.argv[1])).upper()
    check_device(device)
    root = Path(tempfile.mkdtemp(prefix="SealedPocket-upgrade-"))
    print(f"Local test artifacts: {root}", flush=True)
    old = stage_previous(root)
    test(root, old, device, "seed", "Tests/SeedPreviousVault/testSeedEmptyLibrary")
    before = snapshot(device, previous=True)
    test(root, ROOT, device, "unlock", "UITests/VaultProtectionUITests/"
         "testRepeatedProtectionNavigationKeepsOwnerGateAndCheckReachable")
    require(snapshot(device, previous=False) == before, "Identifiers or encrypted contents changed")
    test(root, ROOT, device, "guest", "UITests/VaultProtectionUITests/testGuestCannotAccessProtection")
    test(root, ROOT, device, "read", "Tests/VaultProtectionFixtureTests/testReadMediaAcrossDevices")
    require(snapshot(device, previous=False) == before, "Contents changed after reopening")
    print("PASS • 1.3.11 → 2.0 • originals, diary, root library, thumbnails, owner and guest checks")


if __name__ == "__main__":
    main()
