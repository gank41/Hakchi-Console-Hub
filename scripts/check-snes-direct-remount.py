#!/usr/bin/env python3
"""Verify both interrupted publication and interrupted cleanup on a disposable Mac disk."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def conflicts(binary, root, profiles, fixture, env):
    # Exercise refusal using copies, leaving the remounted test volume intact.
    for case in ("wrong-marker", "different-live", "corrupt-prior", "unrelated-prior",
                 "absent-prior", "wrong-history", "stage-remains", "extra-checkpoint",
                 "interrupted-before-replace", "other-pending"):
        copy = root / ("copy-" + case)
        private = root / ("runtime-" + case)
        private.mkdir(mode=0o700)
        shutil.copytree(profiles, copy)
        (previous,) = copy.rglob("previous")
        work = previous.parent
        current = work.parent / "battery.bundle"
        (older,) = [p for p in work.parent.glob("checkpoint-*") if p != work]
        if case == "wrong-marker":
            (work / "commit.ok").write_bytes(b"wrong")
        elif case == "different-live":
            current.write_bytes(previous.read_bytes())
        elif case == "corrupt-prior":
            previous.write_bytes(b"damaged")
        elif case == "unrelated-prior":
            # Valid game and checksums, but absent from committed history.
            data = bytearray(previous.read_bytes())
            data[-1] ^= 1
            data[187:219] = hashlib.sha256(data[:187] + data[219:]).digest()
            previous.write_bytes(data)
        elif case == "absent-prior":
            previous.unlink()
        elif case == "wrong-history":
            (older / "commit.ok").write_bytes(b"broken")
        elif case == "stage-remains":
            (work / "save.tmp").touch(mode=0o600)
        elif case == "interrupted-before-replace":
            # Match a stop at the first staging write with a previous battery
            # present. The player must never overwrite this older progress.
            current.write_bytes(previous.read_bytes())
            previous.unlink()
            (work / "commit.ok").unlink()
            (work / "save.tmp").touch(mode=0o600)
        elif case == "other-pending":
            (work.parent / ("pending-" + "3" * 32)).mkdir(mode=0o700)
        else:
            (work.parent / ("checkpoint-" + "4" * 32)).mkdir(mode=0o700)

        def snapshot():
            return {p.relative_to(copy): p.read_bytes() if p.is_file() else None for p in copy.rglob("*")}

        before = snapshot()
        subprocess.run([binary, "--mounted-block", copy, fixture / "roms", private], env=env, check=True)
        if snapshot() != before or list(private.iterdir()):
            raise SystemExit("Changed conflicting files during " + case)
    print("Ten conflicting save histories refused without changing files.", flush=True)

    # A crash can also occur before the final marker file even exists.
    copy = root / "no-marker"
    private = root / "runtime-no-marker"
    private.mkdir(mode=0o700)
    shutil.copytree(profiles, copy)
    (previous,) = copy.rglob("previous")
    target = previous.parent.parent / "battery.bundle"
    marker = previous.parent / "commit.ok"
    saved = (previous.read_bytes(), target.read_bytes())
    marker.unlink()
    subprocess.run([binary, "--mounted-updated", copy, fixture / "roms", private], env=env, check=True)
    if (previous.read_bytes(), target.read_bytes()) != saved or marker.stat().st_size != 88:
        raise SystemExit("Missing receipt recovery did not preserve both saves")


def main(binary, fixture):
    env = dict(os.environ, HC_SYNC_MODULE_DESKTOP=str(fixture / "module.desktop"))
    if sys.platform != "darwin":
        raise SystemExit("The remount integration test uses macOS disk images.")
    root = Path(tempfile.mkdtemp(prefix="hakchi-save-disk-")).resolve()
    image, mount = root / "fixture.dmg", root / "volume"
    try:
        mount.mkdir()
        subprocess.run(["hdiutil", "create", "-size", "16m", "-fs", "HFS+",
                        "-volname", "HakchiSaveFixture", str(image)], check=True)
        # Separate processes and remounts for initial recovery, later receipt
        # recovery and reloading progress without carrying any process state.
        for first, expected in (("--mounted-save", 0), ("--mounted-stage", 71)):
            sequence = [(first, expected), ("--mounted-load", 0), ("--mounted-load", 0),
                        ("--mounted-replace", 72), ("--mounted-updated", 0), ("--mounted-updated", 0)]
            for run, (action, code) in enumerate(sequence):
                private = root / f"runtime-{first}-{run}"
                private.mkdir(mode=0o700)
                subprocess.run(["hdiutil", "attach", "-nobrowse", "-owners", "on",
                                "-mountpoint", str(mount), str(image)], check=True)
                try:
                    profiles = mount / f"profiles-{first}"
                    if run == 0:
                        profiles.mkdir(mode=0o700)
                    if run == 4 and first == "--mounted-stage":
                        conflicts(binary, root, profiles, fixture, env)
                    result = subprocess.run([binary, action, profiles, fixture / "roms", private], env=env)
                    if result.returncode != code:
                        raise SystemExit(f"{first} run {run} returned unexpected status {result.returncode}")
                finally:
                    subprocess.run(["hdiutil", "detach", str(mount)], check=True)
            print(f"Verified original and updated save and clock through remounts after {first}", flush=True)
    finally:
        if not mount.is_mount():
            shutil.rmtree(root)


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
