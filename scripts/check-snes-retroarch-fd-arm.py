#!/usr/bin/env python3
"""Run the unmodified Hakchi ARM player and core in a disposable Linux guest.

Supply trusted local module archives and a private library directory. The guest
uses a synthetic test ROM and temporary saves, has no network or console, and
does not model the SNES kernel, graphics, input, RESET or power. The initramfs
contains private runtime libraries: keep the output private and do not publish it.
"""
import argparse
import hashlib
import importlib.util
import os
from pathlib import Path
import subprocess
import tarfile


def checked(path, expected):
    if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
        raise SystemExit(f"Unexpected input: {path.name}")


def member(archive_path, name):
    with tarfile.open(archive_path) as archive:
        entry = archive.getmember(name)
        if not entry.isfile() or entry.size > 10_000_000:
            raise SystemExit("Unexpected module member")
        return archive.extractfile(entry).read()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("kernel", "busybox", "zig", "qemu", "retroarch-hmod", "core-hmod", "sysroot", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    checked(args.kernel, "1ae18b60e4720ef744afac6fb51d18a1cd377521072dab55772c2fc09ed290d4")
    checked(args.busybox, "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6")
    checked(args.retroarch_hmod, "b45f0ab0fe5331b0e9cc3f1be9de102e698d3eb717db1c68f324b78a2806c0b2")
    checked(args.core_hmod, "61921c714db23dab8cfe1d0bb80204b7bfeb7c5b0f45cc7ce5b02a815d826e03")
    repo = Path(__file__).resolve().parent.parent
    output_path = args.output.resolve(strict=False)
    if output_path == repo or repo in output_path.parents:
        raise SystemExit("Choose a private output directory outside the repository")
    if args.output.exists() or args.output.is_symlink():
        raise SystemExit("Choose a new private output directory")
    args.output.mkdir(mode=0o700)
    source = repo / "tools/snes-compatibility-launch/direct-owner"
    spec = importlib.util.spec_from_file_location("hc_arm_archive", repo / "scripts/check-snes-direct-procfd-arm.py")
    helpers = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helpers)
    env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(args.output / "zig-global"), ZIG_LOCAL_CACHE_DIR=str(args.output / "zig-local"))
    runner = args.output / "runner"
    subprocess.run([str(args.zig), "cc", "-target", "arm-linux-musleabihf", "-static", "-Os", "-std=c11",
                    "-Wall", "-Wextra", "-Werror", "-I", str(source), str(source / "test-real-retroarch-arm.c"),
                    str(source / "direct-player-config.c"), "-o", str(runner)], check=True, env=env)

    # A minimal original program writes one byte to cartridge SRAM and loops.
    rom = bytearray(32768)
    rom[:11] = bytes([0x78, 0x18, 0xfb, 0xa9, 0x42, 0x8f, 0x64, 0x00, 0x70, 0x80, 0xfe])
    rom[0x7fc0:0x7fd5] = b"HCH SYNTHETIC TEST   "
    rom[0x7fd5:0x7fdb] = bytes([0x20, 0x02, 0x05, 0x03, 0x01, 0x00])
    rom[0x7fdc:0x7fe0] = bytes([0, 0, 0xff, 0xff])
    rom[0x7ffc:0x7ffe] = b"\x00\x80"
    config = b'''video_driver = "null"\naudio_driver = "null"\ninput_driver = "null"\nmenu_driver = "rgui"\nconfig_save_on_exit = "false"\nauto_overrides_enable = "false"\nhistory_list_enable = "false"\nstdin_cmd_enable = "true"\nnetwork_cmd_enable = "false"\nautosave_interval = "1"\nsavefile_directory = "/missing"\n'''
    init = b'''#!/bin/sh\nB=/probe/busybox\n"$B" mount -t devtmpfs devtmpfs /dev\nexec </dev/console >/dev/console 2>&1\n"$B" mount -t proc proc /proc\nexport LD_LIBRARY_PATH=/lib:/usr/lib\necho CASE_INITIAL\n/probe/runner 200 7 0 0 || echo ARM_REAL_PLAYER_FAIL\n"$B" cp /save/200.srm /save/100.srm || echo ARM_REAL_PLAYER_FAIL\necho CASE_RELOAD\n/probe/runner 100 7 2 0 || echo ARM_REAL_PLAYER_FAIL\n"$B" sed -i 's/autosave_interval = "1"/autosave_interval = "0"/' /run/swifthakchi/compat/retroarch.cfg\necho CASE_TERM_NO_AUTOSAVE\n/probe/runner 200 3 1 0 || echo ARM_REAL_PLAYER_FAIL\necho CASE_QUIT_NO_AUTOSAVE\n/probe/runner 200 3 1 1 || echo ARM_REAL_PLAYER_FAIL\n"$B" tail -n 15 /probe/player.log\n"$B" poweroff -f\n'''
    dirs = (".", "bin", "dev", "proc", "tmp", "probe", "lib", "usr", "usr/lib", "run", "run/swifthakchi", "run/swifthakchi/compat", "save", "config")
    entries = [(name, 0o40700 if name in ("save", "config") else 0o40755, b"") for name in dirs]
    entries += [("init", 0o100755, init), ("probe/busybox", 0o100755, args.busybox.read_bytes()),
                ("bin/sh", 0o120777, b"../probe/busybox"), ("probe/runner", 0o100755, runner.read_bytes()),
                ("probe/game.sfc", 0o100644, bytes(rom)),
                ("run/swifthakchi/compat/retroarch", 0o100755, member(args.retroarch_hmod, "bin/retroarch")),
                ("run/swifthakchi/compat/snes9x2010_libretro.so", 0o100755, member(args.core_hmod, "etc/libretro/core/snes9x2010_libretro.so")),
                ("run/swifthakchi/compat/retroarch.cfg", 0o100644, config)]
    for path in args.sysroot.iterdir():
        if path.name != "objects" and path.is_file():
            entries.append(("lib/" + path.name, 0o100755, path.read_bytes()))
    # The available library capture lacks this name; alias the captured Mali
    # library for the headless guest only. This is not a console-runtime claim.
    if not any(name == "lib/libGLESv1_CM.so" for name, _, _ in entries):
        entries.append(("lib/libGLESv1_CM.so", 0o120777, b"libMali.so"))
    image = args.output / "ram.cpio"
    image.write_bytes(helpers.archive(entries))
    command = [str(args.qemu), "-M", "virt", "-cpu", "cortex-a15", "-m", "256M", "-accel", "tcg",
               "-display", "none", "-monitor", "none", "-serial", "stdio", "-nic", "none", "-no-reboot",
               "-kernel", str(args.kernel), "-initrd", str(image), "-append", "console=ttyAMA0 rdinit=/init panic=1"]
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120, check=False)
    (args.output / "guest.log").write_bytes(result.stdout)
    text = result.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
    try:
        cases = {name: text.split("CASE_" + name + "\n", 1)[1].split("CASE_", 1)[0]
                 for name in ("INITIAL", "RELOAD", "TERM_NO_AUTOSAVE", "QUIT_NO_AUTOSAVE")}
    except IndexError:
        raise SystemExit("Guest did not complete the cases; inspect its private log")
    expected = {"INITIAL": "MARKER=66 NEXT=0", "RELOAD": "MARKER=66 NEXT=57",
                "TERM_NO_AUTOSAVE": "MARKER=17 NEXT=57", "QUIT_NO_AUTOSAVE": "MARKER=17 NEXT=57"}
    if result.returncode or "ARM_REAL_PLAYER_FAIL" in text or any(
        "PLAYER_PREMATURE=0 STATUS=15" not in cases[name] or expected[name] not in cases[name] for name in cases
    ):
        raise SystemExit("ARM player behavior differed; inspect its private log")
    print("Actual ARM player: periodic SRAM save and changed-descriptor reload passed with a synthetic game.")
    print("With autosave disabled, SIGTERM and stdin QUIT did not produce a clean exit or final save in this headless setup.")
    print("The generic guest has no SNES graphics driver: this does not establish console shutdown behavior.")


if __name__ == "__main__":
    main()
