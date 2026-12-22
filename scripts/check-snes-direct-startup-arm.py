#!/usr/bin/env python3
"""Boot an isolated ARM guest and check the app's actual SNES module loader.

Create a fresh fixture first with HC_LOCAL_HMOD_DIRECTORY set and
HC_DIRECT_STARTUP_FIXTURE=/private/tmp/<new-folder> swift test --filter
SNESHakchiModuleRuntimeTests/exportDirectStartupForARM. No console, ROM,
firmware dump, networking or writable disk is used in this test.
"""
import argparse
import importlib.util
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ("fixture", "kernel", "busybox", "qemu"):
        parser.add_argument("--" + option, type=Path, required=True)
    args = parser.parse_args()
    spec = importlib.util.spec_from_file_location("archive", Path(__file__).with_name("check-snes-direct-procfd-arm.py"))
    helpers = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helpers)
    helpers.checked(args.kernel, "1ae18b60e4720ef744afac6fb51d18a1cd377521072dab55772c2fc09ed290d4")
    helpers.checked(args.busybox, "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6")
    archive_hash = "9134c4c42365da7858c59d80a64a226b451b79e186c545658eba01b863806c03"
    helpers.checked(args.fixture / "archive.tar", archive_hash)
    runtime = "mnt/swifthakchi"
    storage = "var/lib/swifthakchi/snes-compat/hmod"
    entries = [(name, 0o40755, b"") for name in
               ("bin", "dev", "proc", "tmp", "mnt", runtime, "var", "var/lib",
                "var/lib/swifthakchi", "var/lib/swifthakchi/snes-compat", storage)]
    entries += [(runtime + "/busybox", 0o100755, args.busybox.read_bytes()),
                ("bin/sh", 0o120777, b"../mnt/swifthakchi/busybox"),
                (storage + "/" + archive_hash + ".tar", 0o100600, (args.fixture / "archive.tar").read_bytes())]
    for name in ("direct-player-v18", "hakchi-module-files.sha256", "hakchi-module-loader"):
        entries.append((runtime + "/" + name, 0o100600, (args.fixture / name).read_bytes()))
    init = b"""#!/bin/sh
R=/mnt/swifthakchi
B=$R/busybox
$B mount -t devtmpfs devtmpfs /dev
exec </dev/console >/dev/console 2>&1
trap '$B poweroff -f' EXIT
set -eu
$B mount -t proc proc /proc
# Match the 8 MiB RAM filesystem used for the player. Reserve 2 MiB for
# the original shared libraries, management utilities and menu files.
$B mkdir /tmp/staging
$B cp -a "$R" /tmp/staging/
$B mount -t tmpfs -o size=8m,mode=0700,nosuid,nodev tmpfs /mnt
B=/tmp/staging/swifthakchi/busybox
$B cp -a /tmp/staging/swifthakchi /mnt/
$B dd if=/dev/zero of="$R/runtime-reserve" bs=1024 count=2048
load() { "$B" sh "$R/hakchi-module-loader" "$@"; }
target=$R/hakchi-module/bin/direct-player
if load --check; then exit 1; fi
$B mv "$R/direct-player-v18" "$R/reference"
echo "wrong player" > "$R/direct-player-v18"
if load; then exit 1; fi
test ! -e "$R/hakchi-module"
$B rm -rf "$R/hakchi-module-stage"
$B mv "$R/reference" "$R/direct-player-v18"
load
test -x "$target"
$B cmp "$target" "$R/direct-player-v18"
load --check
load
echo "broken" >> "$target"
if load --check; then exit 1; fi
if load; then exit 1; fi
echo ARM_DIRECT_STARTUP_PASS
"""
    entries.append(("init", 0o100755, init))
    with tempfile.TemporaryDirectory() as scratch:
        image = Path(scratch) / "init.cpio"
        image.write_bytes(helpers.archive(entries))
        result = subprocess.run([str(args.qemu), "-M", "virt", "-cpu", "cortex-a15", "-m", "256M",
                                 "-accel", "tcg", "-display", "none", "-monitor", "none", "-serial", "stdio",
                                 "-nic", "none", "-no-reboot", "-kernel", str(args.kernel), "-initrd", str(image),
                                 "-append", "console=ttyAMA0 rdinit=/init panic=1"],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
    output = result.stdout.decode(errors="replace").splitlines()
    if result.returncode or output.count("ARM_DIRECT_STARTUP_PASS") != 1:
        raise SystemExit("ARM startup checks failed\n" + "\n".join(output[-15:]))
    print("ARM loader verified the updated player from the original archive and rejected damaged launchers.")


if __name__ == "__main__":
    main()
