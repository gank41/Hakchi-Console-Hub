#!/usr/bin/env python3
"""Run live RESET through the direct session owner and real ARM player.

Use the fixture from check-snes-direct-startup-arm.py and local libraries from
check-snes-retroarch-fd-arm.py. The isolated guest has a simulated display,
menu, power switch and profile disk. No network or physical device is used.
"""
import argparse
import base64
import hashlib
import importlib.util
import os
from pathlib import Path
import re
import subprocess
import tempfile


def build(repo, src, zig, scratch, save_kib):
    owner = repo / "tools/snes-compatibility-launch/direct-owner"
    base = owner.parent
    shared = base / "experimental-console"
    crypto = repo / "vendor/mbedtls"
    env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(scratch / "global"),
               ZIG_LOCAL_CACHE_DIR=str(scratch / "cache"))
    # Verify the unmodified production build before linking test doubles.
    subprocess.run(["sh", str(repo / "scripts/build-snes-direct-module-owner.sh"),
                    str(scratch / "production")], check=True, env=dict(env, ZIG=str(zig)))
    cc = [str(zig), "cc", "-target", "arm-linux-musleabihf", "-static", "-Os", "-UNDEBUG",
          "-std=c11", "-Wall", "-Wextra", "-Werror"]
    subprocess.run(cc + [str(src / "test-guest-menu.c"), "-o", str(scratch / "manager")], check=True, env=env)
    subprocess.run([str(zig), "cc", "-target", "arm-linux-gnueabihf.2.23", "-Os", "-shared",
                    "-fPIC", "-lc", "-Wl,-soname,libEGL.so", str(src / "guest-display.c"),
                    "-o", str(scratch / "libEGL.so")], check=True, env=env)
    units = """ram-menu-signal-console-owner ram-menu-lifecycle ram-trial-controls ram-trial-owner
        ram-trial-run ram-trial-power-state direct-module-entry direct-player-config direct-session
        direct-completed-session direct-pending-session direct-save-binding direct-save-bound
        direct-save-commit direct-save-handoff direct-save-inventory direct-save-load direct-save-monitor
        direct-save-pair direct-save-pair-publish direct-save-pair-recovery""".split()
    stock = "nonce-sequence launch-request ram-menu-term stock-power-open stock-power-input stock-reset-discovery stock-reset-input".split()
    args = ["-Wno-unused-function", "-DHC_OWNER_LOCK_INHERIT", "-DHC_DIRECT_SESSION_MONITOR_CANDIDATE",
            "-DHC_DIRECT_MODULE_OWNER", "-ffunction-sections", "-fdata-sections"]
    for directory in [owner, shared, base, crypto / "include", crypto / "library"]:
        args.extend(["-I", str(directory)])
    for directory, names in [(owner, units), (shared, stock), (crypto / "library", ["sha256", "platform_util"]),
                             (base, "arguments transitions autosave_publish autosave_target owned_directory".split())]:
        args.extend(str(directory / (unit + ".c")) for unit in names)
    subprocess.run(cc + args + [f"-DHC_GUEST_SAVE_BYTES={save_kib * 1024}",
                    str(src / "test-guest-hardware.c"), "-Wl,--gc-sections",
                    "-Wl,--wrap=hc_write_checkpoint_file", "-Wl,--wrap=fstatfs", "-Wl,--wrap=hc_stock_power_open_named", "-lpthread",
                    "-o", str(scratch / "owner")], check=True, env=env)


def synthetic(save_kib):
    # 3 MiB or 1.5 MiB LoROM, 2 or 8 KiB of battery RAM. Set a marker once, change it when
    # reloaded and leave it unchanged on the third launch.
    game = bytearray(3 * 1024 * (1024 if save_kib == 2 else 512))
    code = bytes.fromhex("78 18 fb af 64 00 70 29 fe c9 42 f0 04 a9 42 80 02 a9 43 8f 64 00 70 80 fe")
    game[:len(code)] = code
    game[0x7fc0:0x7fd5] = b"HCH SYNTHETIC TEST   "
    rom_code, ram_code = {2: (12, 1), 8: (11, 3)}[save_kib]
    game[0x7fd5:0x7fdb] = bytes([0x20, 2, rom_code, ram_code, 2, 0])
    game[0x7fdc:0x7fe0] = bytes([0, 0, 0xff, 0xff])
    game[0x7ffc:0x7ffe] = b"\x00\x80"
    return bytes(game)


CORE = "1f591a28ed57bc9ccee389a8468991878be481fdd1abffe3b40f52cae2deb0e7"
ARCHIVE = "9134c4c42365da7858c59d80a64a226b451b79e186c545658eba01b863806c03"
GAME = "CLV-U-R0001"
FILE = re.compile(r"battery\.bundle|(?:pending|finished)-[a-f0-9]{32}/session\.pending|"
                  r"checkpoint-[a-f0-9]{32}/(?:expected\.bundle|save\.tmp|commit\.ok|previous)")


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def sha(data):
    return hashlib.sha256(data).digest()


def read_files(output, save_kib=2):
    # Only carry regular save files over to the next guest. Never mount the
    # guest on the host, extract a guest archive, or copy the emulator's RAM.
    files = {}
    for name, encoded in re.findall(r"^FILE ([^\n]+)\n(.*?)^END_FILE$", output, re.M | re.S):
        require(FILE.fullmatch(name) and name not in files, "Unexpected profile entry")
        data = base64.b64decode("".join(encoded.splitlines()), validate=True)
        require(len(data) <= 219 + save_kib * 1024, "Oversized profile entry")
        files[name] = data
    require(0 < len(files) == output.count("END_FILE\n"), "Incomplete profile readback")
    return files


def check_bundle(data, marker, save_kib):
    require(len(data) == 219 + save_kib * 1024 and data[:16] == b"HCSPV1\0\0HCLREQ1\0" and
            data[16:27] == GAME.encode() and data[27:91] == sha(synthetic(save_kib)).hex().encode() and
            any(data[91:107]) and any(data[107:115]) and data[115:179] == CORE.encode() and
            data[179:187] == (save_kib * 1024).to_bytes(8, "little") and
            data[187:219] == sha(data[:187] + data[219:]) and data[219 + 100] == marker,
            "Save identity, data, size or checksum changed unexpectedly")


def checkpoint(files, bundle):
    matches = [name.split("/")[0] for name, value in files.items()
               if name.endswith("/expected.bundle") and value == bundle]
    require(len(matches) == 1, "Missing or duplicate recovery copy")
    return matches[0]


def check_pending(files, save_kib):
    require(len(files) == 3, "Unexpected files at the interrupted write")
    marks = [name for name in files if name.startswith("pending-")]
    require(len(marks) == 1, "Expected exactly one pending record")
    pending = marks[0]
    nonce = bytes.fromhex(pending.split("/")[0][8:])
    saved = files["checkpoint-" + nonce.hex() + "/expected.bundle"]
    check_bundle(saved, 0x42, save_kib)
    record = b"HCPEND1\0" + saved[8:115] + nonce
    require(files[pending] == record + sha(record) and
            files["checkpoint-" + nonce.hex() + "/save.tmp"] == b"",
            "Expected a matching pending session and empty staging file")
    return saved


def finished_records(snapshot):
    records = {name.replace("pending-", "finished-"): value
               for name, value in snapshot.items() if name.startswith("pending-")}
    require(len(records) == 1, "Expected one interrupted session")
    return records


def check_clean(files, history, finished=None):
    expected = {"battery.bundle": history[-1]}
    if finished:
        expected.update(finished)
    for index, saved in enumerate(history):
        name = checkpoint(files, saved)
        prefix = b"HCCMT1\0\0" + bytes.fromhex(name[11:]) + sha(saved)
        expected[name + "/expected.bundle"] = saved
        expected[name + "/commit.ok"] = prefix + sha(prefix)
        if index:
            expected[name + "/previous"] = history[index - 1]
    require(files == expected, "Unfinished session or unexpected save, marker or previous copy")


def boot(args, helpers, scratch, mode, retained, interrupt=False):
    rom = synthetic(args.save_kib)
    digest = sha(rom).hex()
    obj = "var/lib/swifthakchi/snes-v2/objects/" + digest + ".smc"
    root = f"/var/lib/clover/profiles/0/{GAME}/hakchi/hakchi-snes9x2010-1.1d-{CORE}/{digest}"
    runtime = "mnt/swifthakchi"
    entries = []
    folders = set()

    def add(name, data, mode=0o100600):
        for directory in reversed(Path(name).parents):
            if str(directory) != "." and str(directory) not in folders:
                private = str(directory).startswith("probe/retained")
                entries.append((str(directory), 0o40700 if private else 0o40755, b""))
                folders.add(str(directory))
        entries.append((name, mode, data))

    for folder in ["dev", "tmp", "proc", "run", "usr", "usr/lib", "var", "var/lib"]:
        entries.append((folder, 0o40755, b""))
        folders.add(folder)
    add("bin/sh", b"../mnt/swifthakchi/busybox", 0o120777)
    add(runtime + "/busybox", args.busybox.read_bytes(), 0o100755)
    add("probe/data/swifthakchi/snes-compat/hmod/" + ARCHIVE + ".tar",
        (args.fixture / "archive.tar").read_bytes())
    for name in ("direct-player-v18", "hakchi-module-files.sha256", "hakchi-module-loader"):
        add(runtime + "/" + name, (args.fixture / name).read_bytes())
    add("usr/bin/clover-mcp", (scratch / "manager").read_bytes(), 0o100755)
    add("probe/owner", (scratch / "owner").read_bytes(), 0o100755)
    add("probe/active-reset-guest", b"1")
    if interrupt:
        add("probe/interrupt", b"1")
        if interrupt == "marker":
            add("probe/marker", b"1")
    for name, data in retained.items():
        require(FILE.fullmatch(name), "Invalid retained file")
        add("probe/retained/" + name, data)
    add("sys/devices/knob/power_switch", b"1\n")
    add("probe/data/" + obj[8:], rom)
    add("usr/share/alsa/alsa.conf", b"pcm.default { type null }\n")
    add("lib/libEGL.so", (scratch / "libEGL.so").read_bytes(), 0o100755)
    for lib in sorted(args.sysroot.iterdir()):
        if lib.is_file() and re.fullmatch(r"[\w.-]+\.so(?:\.[0-9.]+)?", lib.name):
            if lib.name not in {"libEGL.so", "libGLESv1_CM.so"}:
                add("lib/" + lib.name, lib.read_bytes(), 0o100755)
    add("lib/libGLESv1_CM.so", b"libMali.so", 0o120777)
    init = b"""#!/bin/sh
B=/mnt/swifthakchi/busybox
$B mount -t devtmpfs devtmpfs /dev
exec </dev/console >/dev/console 2>&1
trap '$B poweroff -f' EXIT
set -eu
umask 077
$B mount -t proc proc /proc
$B mount -t tmpfs tmpfs /tmp
$B mkdir -p /dev/input
: >/dev/fb0
$B mount -t tmpfs tmpfs /var/lib
$B mkdir -p /var/lib/clover/profiles/0
$B cp -a /probe/data/swifthakchi /var/lib/
root=PROFILE
if test -d /probe/retained; then
    $B mkdir -p "$root"
    $B cp -a /probe/retained/. "$root/"
fi
$B sh /mnt/swifthakchi/hakchi-module-loader
$B sh /mnt/swifthakchi/hakchi-module-loader --check
/usr/bin/clover-mcp /OBJECT MODE
$B sh /mnt/swifthakchi/hakchi-module-loader --check
cd "$root"
for f in * */*; do
    test ! -L "$f"
    if test -d "$f"; then continue; fi
    test -f "$f"
    echo "FILE $f"
    $B base64 "$f"
    echo END_FILE
done
echo ALL_DONE
"""
    add("init", init.replace(b"PROFILE", root.encode()).replace(b"OBJECT", obj.encode())
        .replace(b"MODE", mode.encode()), 0o100755)
    image = scratch / "active.cpio"
    image.write_bytes(helpers.archive(entries))
    cmd = [str(args.qemu), "-M", "virt", "-cpu", "cortex-a15", "-m", "256M", "-accel", "tcg",
           "-display", "none", "-monitor", "none", "-serial", "stdio", "-nic", "none", "-no-reboot",
           "-kernel", str(args.kernel), "-initrd", str(image), "-append", "console=ttyAMA0 rdinit=/init panic=1"]
    result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=90)
    output = result.stdout.decode(errors="replace").replace("\r", "")
    outcome = "INTERRUPT_CONFIRMED" if interrupt else "ACTIVE_RESET_PASS"
    require(not result.returncode and "ALL_DONE\n" in output and
            output.count("GUEST_DISPLAY_ACTIVE\n") == 1 and output.count(outcome) == 1,
            "Guest failed before completing " + mode + ":\n" + output[-950:])
    print(mode, next(line for line in output.splitlines() if line.startswith(outcome)), flush=True)
    return read_files(output, args.save_kib)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("kernel", "busybox", "zig", "qemu", "fixture", "sysroot"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--save-kib", type=int, choices=(2, 8), default=2,
                        help="Synthetic cartridge save size in KiB (default 2)")
    args = parser.parse_args()
    repo = Path(__file__).resolve().parent.parent
    src = repo / "tools/snes-compatibility-launch/tests/active-reset"
    spec = importlib.util.spec_from_file_location("guest", repo / "scripts/check-snes-direct-procfd-arm.py")
    helpers = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helpers)
    helpers.checked(args.kernel, "1ae18b60e4720ef744afac6fb51d18a1cd377521072dab55772c2fc09ed290d4")
    helpers.checked(args.busybox, "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6")
    helpers.checked(args.fixture / "archive.tar", ARCHIVE)
    helpers.checked(args.fixture / "hakchi-module-loader",
                    "4aa3f4fde361fc36e45135ea63e42ad0fb40dd5098094c6cd8b70cbbbfdbe893")
    with tempfile.TemporaryDirectory(prefix="snes-active-reset-") as directory:
        scratch = Path(directory)
        build(repo, src, args.zig, scratch, args.save_kib)
        require((scratch / "production").read_bytes() == (args.fixture / "direct-player-v18").read_bytes(),
                "Rebuild the app fixture from the same sources as the guest")
        normal = boot(args, helpers, scratch, "keep-aspect-ratio", {})
        first = normal["battery.bundle"]
        check_bundle(first, 0x42, args.save_kib)
        check_clean(normal, [first])
        # A later RESET can stop after the new bytes are in place but before
        # the receipt is complete. Keep both save generations over a reboot.
        torn = boot(args, helpers, scratch, "pixel-perfect", normal, interrupt="marker")
        latest = torn["battery.bundle"]
        check_bundle(latest, 0x43, args.save_kib)
        path = checkpoint(torn, latest)
        require(torn[path + "/previous"] == first and torn[path + "/commit.ok"] == b"",
                "Expected the previous save and a torn marker")
        resumed = boot(args, helpers, scratch, "crt-filter", torn)
        check_clean(resumed, [first, latest], finished_records(torn))
        interrupted = boot(args, helpers, scratch, "keep-aspect-ratio", {}, interrupt=True)
        recovery = check_pending(interrupted, args.save_kib)
        require(recovery[219:] == first[219:], "Interrupted save differs from clean run")
        recovered = boot(args, helpers, scratch, "pixel-perfect", interrupted)
        second = recovered["battery.bundle"]
        check_bundle(second, 0x43, args.save_kib)
        check_clean(recovered, [recovery, second], finished_records(interrupted))
        reopened = boot(args, helpers, scratch, "crt-filter", recovered)
        require(reopened == recovered, "Reopening unchanged progress modified the save history")
        # A repaired first save leaves a retired session next to the live
        # game. Model a second interruption on that same history, after the
        # replacement reaches disk but before its receipt is complete.
        replaced = boot(args, helpers, scratch, "pixel-perfect", interrupted, interrupt="marker")
        newer = replaced["battery.bundle"]
        check_bundle(newer, 0x43, args.save_kib)
        path = checkpoint(replaced, newer)
        require(replaced[path + "/previous"] == recovery and replaced[path + "/commit.ok"] == b"",
                "Expected a torn receipt after replacing the repaired save")
        original = finished_records(interrupted)
        require(all(replaced.get(k) == v for k, v in original.items()),
                "Replacement lost the original recovery record")
        retired = {**original, **finished_records(replaced)}
        require(len(retired) == 2, "The two interruptions must have distinct sessions")
        confirmed = boot(args, helpers, scratch, "crt-filter", replaced)
        check_clean(confirmed, [recovery, newer], retired)
        again = boot(args, helpers, scratch, "keep-aspect-ratio", confirmed)
        require(again == confirmed, "Cold relaunch changed the twice-recovered save history")
    print("ARM RESET, repeated interruption recovery and unchanged cold relaunch passed.")


if __name__ == "__main__":
    main()
