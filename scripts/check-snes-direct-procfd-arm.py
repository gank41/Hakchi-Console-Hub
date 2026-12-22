#!/usr/bin/env python3
"""Test the candidate's descriptor paths in an isolated ARM Linux RAM guest.

The fake player reads and writes synthetic files. This is not RetroArch, the
SNES kernel, a console test, or authorization to sync or install anything.
"""
import argparse
import hashlib
import os
from pathlib import Path
import subprocess


def archive(entries):
    result = bytearray()
    for inode, (name, mode, data) in enumerate(entries + [("TRAILER!!!", 0, b"")], 1):
        encoded = name.encode("ascii") + b"\0"
        fields = [inode, mode, 0, 0, 2 if mode & 0xF000 == 0x4000 else 1,
                  0, len(data), 0, 0, 0, 0, len(encoded), 0]
        result += b"070701" + b"".join(("%08x" % value).encode("ascii") for value in fields) + encoded
        result += b"\0" * (-len(result) % 4) + data
        result += b"\0" * (-len(result) % 4)
    result += b"\0" * (-len(result) % 512)
    return bytes(result)


def checked(path, expected):
    if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
        raise SystemExit("Unexpected test input: " + path.name)


def main():
    parser = argparse.ArgumentParser()
    for name in ("kernel", "busybox", "zig", "qemu", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--delivery-fixture", type=Path)
    args = parser.parse_args()
    checked(args.kernel, "1ae18b60e4720ef744afac6fb51d18a1cd377521072dab55772c2fc09ed290d4")
    checked(args.busybox, "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6")
    repo = Path(__file__).resolve().parent.parent
    source = repo / "tools/snes-compatibility-launch/direct-owner"
    shared = repo / "tools/snes-compatibility-launch/experimental-console"
    if args.output.is_symlink():
        raise SystemExit("Choose a new, empty output directory")
    args.output.mkdir(parents=True, exist_ok=True)
    if not args.output.is_dir() or any(args.output.iterdir()):
        raise SystemExit("Choose a new, empty output directory")
    binary = args.output / "procfd-test"
    env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(args.output / "zig-global"), ZIG_LOCAL_CACHE_DIR=str(args.output / "zig-local"))
    subprocess.run([str(args.zig), "cc", "-target", "arm-linux-musleabihf", "-static", "-Os", "-std=c11",
                    "-Wall", "-Wextra", "-Werror", "-DHC_OWNER_LOCK_INHERIT", "-ffunction-sections", "-fdata-sections",
                    "-I", str(source), "-I", str(shared), str(source / "test-direct-procfd-arm.c"),
                    str(source / "ram-trial-owner.c"), "-Wl,--gc-sections", "-o", str(binary)], check=True, env=env)
    bootstrap = args.output / "bootstrap-test"
    subprocess.run([str(args.zig), "cc", "-target", "arm-linux-musleabihf", "-static", "-Os", "-std=c11",
                    "-Wall", "-Wextra", "-Werror", "-Wno-unused-function", "-DHC_OWNER_LOCK_INHERIT", "-DHC_RAM_PROCFD_TRIAL",
                    "-ffunction-sections", "-fdata-sections", "-I", str(source), "-I", str(shared),
                    "-I", str(source.parent), "-I", str(repo / "vendor/mbedtls/include"),
                    "-I", str(repo / "vendor/mbedtls/library"), str(source / "test-direct-trial-bootstrap-arm.c"),
                    str(source / "ram-trial-owner.c"),
                    str(source / "direct-player-config.c"),
                    str(shared / "verified-launch.c"), str(repo / "vendor/mbedtls/library/sha256.c"),
                    str(repo / "vendor/mbedtls/library/platform_util.c"), "-Wl,--gc-sections", "-Wl,--wrap=flock", "-o", str(bootstrap)],
                   check=True, env=env)
    config = args.output / "config-test"
    subprocess.run([str(args.zig), "cc", "-target", "arm-linux-musleabihf", "-static", "-Os", "-UNDEBUG", "-std=c11",
                    "-Wall", "-Wextra", "-Werror", "-I", str(source), str(source / "test-direct-player-config.c"),
                    str(source / "direct-player-config.c"), "-o", str(config)], check=True, env=env)
    pair = args.output / "pair-test"
    subprocess.run([str(args.zig), "cc", "-target", "arm-linux-musleabihf", "-static", "-Os", "-UNDEBUG", "-std=c11",
                    "-Wall", "-Wextra", "-Werror", "-I", str(source), "-I", str(shared),
                    "-I", str(repo / "vendor/mbedtls/include"), "-I", str(repo / "vendor/mbedtls/library"),
                    str(source / "test-direct-save-pair.c"), str(source / "direct-save-pair.c"),
                    str(shared / "launch-request.c"), str(repo / "vendor/mbedtls/library/sha256.c"),
                    str(repo / "vendor/mbedtls/library/platform_util.c"), "-o", str(pair)], check=True, env=env)
    recovery = args.output / "direct-recovery"
    persistent = args.output / "persistent-test"
    owner_sources = ("test-direct-persistent-session-arm.c", "direct-session.c", "direct-completed-session.c", "direct-pending-command.c",
                     "direct-save-binding.c", "direct-save-bound.c", "direct-save-load.c", "direct-save-monitor.c",
                     "direct-save-handoff.c", "direct-save-pair.c", "direct-save-pair-publish.c",
                     "direct-save-pair-recovery.c", "direct-save-inventory.c", "direct-save-commit.c",
                     "direct-pending-session.c", "ram-trial-owner.c", "ram-trial-controls.c")
    subprocess.run([str(args.zig), "cc", "-target", "arm-linux-musleabihf", "-static", "-Os", "-UNDEBUG",
                    "-std=c11", "-Wall", "-Wextra", "-Werror", "-DHC_OWNER_LOCK_INHERIT",
                    "-ffunction-sections", "-fdata-sections", "-I", str(source), "-I", str(shared),
                    "-I", str(source.parent), "-I", str(repo / "vendor/mbedtls/include"),
                    "-I", str(repo / "vendor/mbedtls/library"), *(str(source / name) for name in owner_sources),
                    str(shared / "launch-request.c"), str(shared / "stock-power-input.c"),
                    str(shared / "stock-reset-input.c"), *(str(source.parent / name) for name in
                    ("autosave_target.c", "autosave_publish.c", "owned_directory.c")),
                    str(repo / "vendor/mbedtls/library/sha256.c"), str(repo / "vendor/mbedtls/library/platform_util.c"),
                    "-Wl,--gc-sections", "-Wl,--wrap=flock", "-Wl,--wrap=hc_write_checkpoint_file",
                    "-o", str(persistent)], check=True, env=env)
    subprocess.run(["sh", str(repo / "scripts/build-snes-direct-recovery.sh"), str(recovery)],
                   check=True, env=dict(env, ZIG=str(args.zig)))
    init = b'''#!/bin/sh\nB=/probe/busybox\n"$B" mount -t devtmpfs devtmpfs /dev\nexec </dev/console >/dev/console 2>&1\n"$B" mount -t proc proc /proc\n/probe/test || echo DIRECT_PROCFD_ARM_FAIL\n/probe/bootstrap || echo DIRECT_TRIAL_BOOTSTRAP_ARM_FAIL\n/probe/config || echo DIRECT_PLAYER_CONFIG_ARM_FAIL\nif /probe/pair; then echo DIRECT_PAIR_ARM_PASS; else echo DIRECT_PAIR_ARM_FAIL; fi\nif (\n  "$B" cp /probe/direct-recovery /tmp/helper || exit 1\n  "$B" cp /probe/busybox /tmp/replacement || exit 1\n  exec 9</tmp/helper || exit 1\n  expected=$("$B" sha256sum /probe/direct-recovery) || exit 1\n  observed=$("$B" sha256sum /proc/self/fd/9) || exit 1\n  [ "${expected%% *}" = "${observed%% *}" ] || exit 1\n  "$B" mv /tmp/replacement /tmp/helper || exit 1\n  changed=$("$B" sha256sum /tmp/helper) || exit 1\n  [ "${observed%% *}" != "${changed%% *}" ] || exit 1\n  printf x | /proc/self/fd/9 --invalid >/dev/null 2>&1\n  [ "$?" = 2 ] || exit 1\n  "$B" cat /probe/pending-input | /proc/self/fd/9 --observe-pending > /tmp/pending-result || exit 1\n  "$B" cmp /probe/pending-expected /tmp/pending-result || exit 1\n  "$B" cat /probe/pending-list-input | /proc/self/fd/9 --list-pending > /tmp/pending-list-result || exit 1\n  "$B" cmp /probe/pending-list-expected /tmp/pending-list-result || exit 1\n  "$B" cat /probe/pending-unseen-input | /proc/self/fd/9 --list-pending > /tmp/pending-unseen-result || exit 1\n  "$B" cmp /probe/pending-unseen-expected /tmp/pending-unseen-result\n); then echo DIRECT_HELD_HELPER_ARM_PASS; else echo DIRECT_HELD_HELPER_ARM_FAIL; fi\n"$B" poweroff -f\n'''
    init = init.replace(b'/probe/test ||', b'/probe/persistent --stock-kernel\n/probe/persistent --file-locks\n/probe/test ||')
    if args.delivery_fixture:
        script = (args.delivery_fixture / "script").read_text()
        marker = "# SNES_DIRECT_RECOVERY_DELIVERY_BODY\n"
        if script.count(marker) != 1:
            raise SystemExit("Invalid delivery fixture")
        delivery = '''#!/bin/sh
set -eu
set -o pipefail
B=/probe/busybox; R=/mnt/swifthakchi; M=/mnt
regular() { test -f "$1" && test ! -L "$1" && test "$("$B" stat -c '%u' "$1")" = 0 && test "$("$B" stat -c '%h' "$1")" = 1; }
directory() { test -d "$1" && test ! -L "$1" && test "$("$B" stat -c '%u' "$1")" = 0; }
current_selection() { :; }
no_game() { :; }
''' + script.split(marker, 1)[1]
        trial = b'''if (
  "$B" mount -t tmpfs -o rw,exec tmpfs /mnt || exit 1
  "$B" mkdir -m 700 /mnt/swifthakchi || exit 1
  "$B" cat /probe/delivery-input | /bin/sh /probe/delivery-script > /tmp/delivery-reply || exit 1
  "$B" cmp /probe/delivery-expected /tmp/delivery-reply || exit 1
  "$B" cat /probe/delivery-input | /bin/sh /probe/delivery-script > /tmp/delivery-reply || exit 1
  "$B" cmp /probe/delivery-expected /tmp/delivery-reply || exit 1
  helper_hash=$("$B" sha256sum /probe/direct-recovery) || exit 1
  installed=/mnt/swifthakchi/direct-recovery-${helper_hash%% *}
  "$B" cmp /probe/direct-recovery "$installed" || exit 1
  "$B" mkdir /tmp/existing-directory || exit 1
  if "$B" ln -T "$installed" /tmp/existing-directory; then exit 1; fi
); then echo DIRECT_DELIVERY_ARM_PASS; else echo DIRECT_DELIVERY_ARM_FAIL; fi
'''
        init = init.replace(b'"$B" poweroff -f\n', trial + b'"$B" poweroff -f\n')
    entries = [(name, 0o40755, b"") for name in (".", "bin", "dev", "proc", "tmp", "probe", "mnt")]
    entries += [("init", 0o100755, init), ("probe/busybox", 0o100755, args.busybox.read_bytes()),
                ("probe/test", 0o100755, binary.read_bytes()), ("probe/bootstrap", 0o100755, bootstrap.read_bytes()),
                ("probe/config", 0o100755, config.read_bytes()), ("probe/pair", 0o100755, pair.read_bytes()),
                ("probe/persistent", 0o100755, persistent.read_bytes()), ("probe/direct-recovery", 0o100755, recovery.read_bytes()),
                ("bin/sh", 0o120777, b"../probe/busybox")]
    if args.delivery_fixture:
        entries += [("probe/delivery-script", 0o100700, delivery.encode()),
                    ("probe/delivery-input", 0o100600, (args.delivery_fixture / "input").read_bytes()),
                    ("probe/delivery-expected", 0o100600, (args.delivery_fixture / "receipt").read_bytes())]
    # A synthetic console profile exercises the real read-only executable.
    # No user ROM, save, or console data is included in this RAM guest.
    digest = hashlib.sha256(b"abc").hexdigest().encode("ascii")
    game = b"CLV-U-A0001"
    request = b"HCLREQ1\0" + game + digest + bytes([1]) + bytes(15) + (1).to_bytes(8, "little")
    nonce = bytes([0x11]) + bytes(15)
    workspace = b"pending-" + nonce.hex().encode("ascii")
    body = b"HCPEND1\0" + request + nonce
    record = body + hashlib.sha256(body).digest()
    engine = "hakchi-snes9x2010-1.1d-1f591a28ed57bc9ccee389a8468991878be481fdd1abffe3b40f52cae2deb0e7"
    parts = ["var", "lib", "clover", "profiles", "0", game.decode(), "hakchi", engine, digest.decode(), workspace.decode()]
    for i in range(len(parts)):
        entries.append(("/".join(parts[:i + 1]), 0o40700 if i >= 5 else 0o40755, b""))
    damaged = b"pending-14000000000000000000000000000000"
    damaged_path = "/".join(parts[:-1] + [damaged.decode()])
    unseen = b"HCLREQ1\0" + b"CLV-U-A0009" + digest + bytes([1]) + bytes(15) + (1).to_bytes(8, "little")
    entries += [("/".join(parts) + "/session.pending", 0o100600, record),
                (damaged_path, 0o40700, b""), (damaged_path + "/session.pending", 0o100600, bytes(164)),
                ("probe/pending-input", 0o100600, request + workspace),
                ("probe/pending-expected", 0o100600, record),
                ("probe/pending-list-input", 0o100600, request),
                ("probe/pending-list-expected", 0o100600, b"HCDPIN1\0" + bytes([2, 0]) + workspace + bytes([1, 163, 0]) + damaged + bytes([2, 0, 0])),
                ("probe/pending-unseen-input", 0o100600, unseen),
                ("probe/pending-unseen-expected", 0o100600, b"HCDPIN1\0" + bytes([255, 255]))]
    initrd = args.output / "procfd.cpio"
    initrd.write_bytes(archive(entries))
    command = [str(args.qemu), "-M", "virt", "-cpu", "cortex-a15", "-m", "192M", "-accel", "tcg",
               "-display", "none", "-monitor", "none", "-serial", "stdio", "-nic", "none", "-no-reboot",
               "-kernel", str(args.kernel), "-initrd", str(initrd), "-append", "console=ttyAMA0 rdinit=/init panic=1"]
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120, check=False)
    (args.output / "guest.log").write_bytes(result.stdout)
    if (result.returncode or b"DIRECT_PROCFD_ARM_PASS" not in result.stdout or b"DIRECT_PROCFD_ARM_FAIL" in result.stdout
            or b"DIRECT_PERSISTENT_PASS --stock-kernel" not in result.stdout or b"DIRECT_PERSISTENT_PASS --file-locks" not in result.stdout
            or b"DIRECT_TRIAL_BOOTSTRAP_ARM_PASS" not in result.stdout or b"DIRECT_TRIAL_BOOTSTRAP_ARM_FAIL" in result.stdout
            or b"DIRECT_PLAYER_CONFIG_PASS" not in result.stdout or b"DIRECT_PLAYER_CONFIG_ARM_FAIL" in result.stdout
            or b"DIRECT_PAIR_ARM_PASS" not in result.stdout or b"DIRECT_PAIR_ARM_FAIL" in result.stdout
            or b"DIRECT_HELD_HELPER_ARM_PASS" not in result.stdout or b"DIRECT_HELD_HELPER_ARM_FAIL" in result.stdout
            or (args.delivery_fixture and (b"DIRECT_DELIVERY_ARM_PASS" not in result.stdout or b"DIRECT_DELIVERY_ARM_FAIL" in result.stdout))):
        raise SystemExit("Isolated ARM descriptor test failed; see guest.log")
    print("ARM Linux descriptor test passed with synthetic ROM, SRAM and clock files; no console accessed.")


if __name__ == "__main__":
    main()
