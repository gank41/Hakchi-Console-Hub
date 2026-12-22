#!/usr/bin/env python3
"""Exercise an exported publisher with pinned BusyBox in a disposable ARM guest.

Inputs and saves are synthetic; this does not contact a console or prove that
its actual kernel, menu, emulator, or power-loss recovery works.
"""
import argparse
import hashlib
from pathlib import Path
import runpy
import subprocess


def main():
    parser = argparse.ArgumentParser()
    for name in ("kernel", "busybox", "qemu", "fixture", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    expected = {
        args.kernel: "1ae18b60e4720ef744afac6fb51d18a1cd377521072dab55772c2fc09ed290d4",
        args.busybox: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6",
    }
    for path, digest in expected.items():
        if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            raise SystemExit("Unexpected test input: " + path.name)
    if args.output.exists() or args.output.is_symlink():
        raise SystemExit("Choose a new output directory")
    args.output.mkdir(parents=True)
    publisher = args.fixture.read_text()
    if publisher.count("/mnt/swifthakchi/busybox") != 1:
        raise SystemExit("Invalid publisher fixture")
    publisher = publisher.replace("/mnt/swifthakchi/busybox", "/probe/dispatch")
    dispatch = b'''#!/bin/sh
B=/probe/busybox
command=$1; shift
if [ "$command" = mv ] && [ "${HC_RACE:-0}" = 1 ]; then
  "$B" rm "$3" || exit 1
  "$B" mkdir "$3" || exit 1
fi
exec "$B" "$command" "$@"
'''
    init = b'''#!/bin/sh
B=/probe/busybox
"$B" mount -t devtmpfs devtmpfs /dev
exec </dev/console >/dev/console 2>&1
. /probe/publisher
if (
  printf 'new progress' >/tmp/pending.srm
  printf 'old progress' >/tmp/cartridge.sram
  export HC_RACE=1
  if (hc_publish_sram /tmp/pending.srm /tmp/cartridge.sram || exit 1; "$B" rm /tmp/pending.srm); then exit 1; fi
  [ "$("$B" cat /tmp/pending.srm)" = 'new progress' ] || exit 1
  printf 'new progress' >/tmp/normal.srm
  printf 'old progress' >/tmp/normal.sram
  export HC_RACE=0
  hc_publish_sram /tmp/normal.srm /tmp/normal.sram || exit 1
  [ "$("$B" cat /tmp/normal.sram)" = 'new progress' ] || exit 1
); then echo SAVE_PUBLISHER_ARM_PASS; else echo SAVE_PUBLISHER_ARM_FAIL; fi
"$B" poweroff -f
'''
    archive = runpy.run_path(str(Path(__file__).with_name("check-snes-direct-procfd-arm.py")))["archive"]
    entries = [(name, 0o40755, b"") for name in (".", "bin", "dev", "tmp", "probe")]
    entries += [("init", 0o100755, init), ("probe/busybox", 0o100755, args.busybox.read_bytes()),
                ("probe/dispatch", 0o100755, dispatch), ("probe/publisher", 0o100700, publisher.encode()),
                ("bin/sh", 0o120777, b"../probe/busybox")]
    initrd = args.output / "guest.cpio"
    initrd.write_bytes(archive(entries))
    command = [str(args.qemu), "-M", "virt", "-cpu", "cortex-a15", "-m", "96M", "-accel", "tcg",
               "-display", "none", "-monitor", "none", "-serial", "stdio", "-nic", "none", "-no-reboot",
               "-kernel", str(args.kernel), "-initrd", str(initrd), "-append", "console=ttyAMA0 rdinit=/init panic=1"]
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90, check=False)
    (args.output / "guest.log").write_bytes(result.stdout)
    if result.returncode or b"SAVE_PUBLISHER_ARM_PASS" not in result.stdout or b"SAVE_PUBLISHER_ARM_FAIL" in result.stdout:
        raise SystemExit("ARM publisher check failed; see guest.log")
    print("ARM BusyBox save publisher check passed using synthetic files; no console accessed.")


if __name__ == "__main__":
    main()
