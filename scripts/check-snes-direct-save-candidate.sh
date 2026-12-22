#!/bin/sh
# Host-only integration checks for the direct player's candidate save handoff.
# These tests do not install the candidate or verify console power-loss recovery.
set -eu
umask 077
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
base="$repo/tools/snes-compatibility-launch"
owner="$base/direct-owner"
shared="$base/experimental-console"
crypto="$repo/vendor/mbedtls"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/hakchi-direct-save.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT HUP INT TERM
if [ -n "${HC_UPSTREAM_HMOD_ARCHIVE:-}" ]; then
  python3 - "$HC_UPSTREAM_HMOD_ARCHIVE" "$owner/direct-save-binding.h" <<'PY'
import hashlib, io, pathlib, re, sys, tarfile, zipfile
archive = pathlib.Path(sys.argv[1]).read_bytes()
assert len(archive) == 13987416
assert hashlib.sha256(archive).hexdigest() == '7b239b11d2c35686dd7778413744199bcb65f4efc77dbdbd648f1afd1bc8c659'
with zipfile.ZipFile(io.BytesIO(archive)) as bundle:
    module = bundle.read('cores/snes9x2010.hmod')
with tarfile.open(fileobj=io.BytesIO(module), mode='r:gz') as tar:
    core = tar.extractfile('etc/libretro/core/snes9x2010_libretro.so').read()
header = pathlib.Path(sys.argv[2]).read_text()
pin = re.search(r'#define HC_DIRECT_SAVE_CORE_SHA256 "([0-9a-f]{64})"', header)
assert pin is not None and hashlib.sha256(core).hexdigest() == pin.group(1)
PY
fi
cc=${CC:-clang}
common="-std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -fsanitize=address,undefined"
# A session-specific append configuration is private, read-only after
# construction, and unlinked before the player can inherit it.
# shellcheck disable=SC2086
"$cc" $common -DHC_DIRECT_CONFIG_TESTING -I "$owner" "$owner/test-direct-player-config.c" "$owner/direct-player-config.c" -o "$scratch/player-config"
"$scratch/player-config"
case "$(uname -s)" in Darwin) linker=-Wl,-dead_strip;; *) linker=-Wl,--gc-sections;; esac
# Fault injection is host-only; fake descriptors model the old-kernel path.
# shellcheck disable=SC2086
"$cc" $common -DHC_NONCE_TEST_LEGACY -I "$shared" "$owner/test-nonce-owned.c" "$shared/nonce-sequence.c" -lpthread -o "$scratch/nonce-owned"
"$scratch/nonce-owned"
# Check that a simulated player keeps its save lock after its owner dies.
# This uses the real fork/exec path but not RetroArch or a console filesystem.
# shellcheck disable=SC2086
"$cc" $common -DHC_OWNER_LOCK_INHERIT -DHC_OWNER_LOCK_TESTING -ffunction-sections -fdata-sections -I "$owner" -I "$shared" \
  "$owner/test-ram-trial-orphan.c" "$owner/ram-trial-owner.c" \
  "$linker" -o "$scratch/orphan"
"$scratch/orphan"
# Exercise bounded snapshot encoding and identity verification before any
# publication. This is not a console recovery or power-loss test.
# shellcheck disable=SC2086
"$cc" $common -I "$owner" -I "$shared" -I "$base" -I "$crypto/include" -I "$crypto/library" \
  "$owner/test-direct-save-pair.c" "$owner/direct-save-pair.c" "$shared/launch-request.c" \
  "$crypto/library/sha256.c" "$crypto/library/platform_util.c" -lpthread -o "$scratch/pair"
HC_DIRECT_PAIR_FIXTURE="$scratch/pair.bin" "$scratch/pair"
# Intentionally split the fixed flags; source and output paths remain quoted.
# shellcheck disable=SC2086
"$cc" $common -DHC_AUTOSAVE_TEST_INJECT -DHC_DIRECT_SAVE_HANDOFF_TESTING -I "$base" \
  "$owner/test-direct-save-handoff.c" "$owner/direct-save-handoff.c" \
  "$base/autosave_target.c" "$base/autosave_publish.c" "$base/owned_directory.c" -o "$scratch/handoff"
"$scratch/handoff"
# shellcheck disable=SC2086
"$cc" $common -DHC_DIRECT_SAVE_LOAD_TESTING -I "$base" -I "$owner" "$owner/test-direct-save-load.c" \
  "$owner/direct-save-load.c" "$base/owned_directory.c" -o "$scratch/load"
"$scratch/load"
# Exercise real child-process exits on both sides of the rename. These do not
# simulate a power failure or prove filesystem recovery after reboot.
# shellcheck disable=SC2086
"$cc" $common -DHC_DIRECT_CRASH_BEFORE_RENAME -Drenameat=hc_direct_test_renameat -ffunction-sections -fdata-sections -I "$base" -I "$owner" -I "$shared" -I "$crypto/include" -I "$crypto/library" \
  "$owner/test-direct-save-crash.c" "$owner/direct-save-handoff.c" "$owner/direct-save-inventory.c" "$owner/direct-save-binding.c" \
  "$shared/launch-request.c" "$base/autosave_target.c" "$base/autosave_publish.c" "$base/owned_directory.c" "$crypto/library/sha256.c" "$crypto/library/platform_util.c" \
  -o "$scratch/crash-before"
"$scratch/crash-before"
# shellcheck disable=SC2086
"$cc" $common -DHC_AUTOSAVE_TEST_AFTER_RENAME -ffunction-sections -fdata-sections -I "$base" -I "$owner" -I "$shared" -I "$crypto/include" -I "$crypto/library" \
  "$owner/test-direct-save-crash.c" "$owner/direct-save-handoff.c" "$owner/direct-save-inventory.c" "$owner/direct-save-binding.c" \
  "$shared/launch-request.c" "$base/autosave_target.c" "$base/autosave_publish.c" "$base/owned_directory.c" "$crypto/library/sha256.c" "$crypto/library/platform_util.c" \
  -o "$scratch/crash"
"$scratch/crash"
# shellcheck disable=SC2086
"$cc" $common -DHC_DIRECT_SAVE_MONITOR_TESTING -DHC_AUTOSAVE_TEST_INJECT -I "$base" -I "$owner" -I "$shared" \
  "$owner/test-direct-save-monitor.c" "$owner/direct-save-monitor.c" "$owner/direct-save-handoff.c" \
  "$owner/ram-trial-controls.c" "$shared/stock-power-input.c" "$shared/stock-reset-input.c" \
  "$base/autosave_target.c" "$base/autosave_publish.c" "$base/owned_directory.c" -o "$scratch/monitor"
"$scratch/monitor"
# Verify that the same ROM used by two different library games receives
# separate saves and that a changed ROM or linked directory is refused.
# shellcheck disable=SC2086
"$cc" $common -DHC_DIRECT_BINDING_TESTING -DHC_DIRECT_SAVE_INVENTORY_TESTING -ffunction-sections -fdata-sections -I "$owner" -I "$shared" -I "$base" -I "$crypto/include" -I "$crypto/library" \
  "$owner/test-direct-save-binding.c" "$owner/direct-save-binding.c" "$owner/direct-save-inventory.c" "$owner/direct-save-load.c" "$owner/direct-save-handoff.c" \
  "$shared/verified-launch.c" "$shared/launch-request.c" "$base/autosave_target.c" "$base/autosave_publish.c" \
  "$base/owned_directory.c" "$crypto/library/sha256.c" "$crypto/library/platform_util.c" "$linker" -lpthread -o "$scratch/binding"
if [ "${HC_DIRECT_CHECK_SWIFT:-0}" = 1 ]; then
  (cd "$repo" && HC_DIRECT_PAIR_FIXTURE="$scratch/pair.bin" \
    swift test --build-system native --disable-sandbox --force-resolved-versions \
    --filter 'SNESDirectSavePairTests' > "$scratch/swift-pair.log" 2>&1) || { cat "$scratch/swift-pair.log"; exit 1; }
  grep -q 'Test run with 3 tests' "$scratch/swift-pair.log" || { cat "$scratch/swift-pair.log"; exit 1; }
  (cd "$repo" && HC_APP_SUPERVISOR_FRAME="$scratch/app-frame" \
    swift test --build-system native --disable-sandbox --force-resolved-versions \
    --filter 'SNESCompatibilityLaunchRequestTests/bindsSelectedGameAndCurrentROMToCanonicalFrame' > "$scratch/swift-test.log" 2>&1) || { cat "$scratch/swift-test.log"; exit 1; }
  grep -q 'Test run with 1 test' "$scratch/swift-test.log" && test -s "$scratch/app-frame" || { cat "$scratch/swift-test.log"; exit 1; }
  HC_BINDING_REQUEST_FRAME="$scratch/app-frame" "$scratch/binding"
  # Check a real app-generated menu placement, request and ROM object across
  # the Swift/C boundary. The game bytes are a synthetic test fixture.
  mkdir -m 700 "$scratch/sync"
  (cd "$repo" && HC_SYNC_BINDING_FIXTURE="$scratch/sync" \
    swift test --build-system native --disable-sandbox --force-resolved-versions \
    --filter 'SNESLibraryReviewDraftTests/hakchiModuleMenuKeepsCheatNamedGameBytesAndUsesInstalledCore' > "$scratch/swift-menu.log" 2>&1) || { cat "$scratch/swift-menu.log"; exit 1; }
  grep -q 'Test run with 1 test' "$scratch/swift-menu.log" && test -s "$scratch/sync/frame" && test -s "$scratch/sync/rom" || { cat "$scratch/swift-menu.log"; exit 1; }
  rom_name=$(cat "$scratch/sync/rom-name")
  case "$rom_name" in *.sfc) digest=${rom_name%.sfc};; *) exit 1;; esac
  case "$digest" in *[!a-f0-9]*|'') exit 1;; esac
  test "${#digest}" = 64
  mkdir -p -m 700 "$scratch/sync/profiles" "$scratch/sync/roms"
  cp "$scratch/sync/rom" "$scratch/sync/roms/$rom_name"
  # shellcheck disable=SC2086
  "$cc" $common -DHC_DIRECT_PAIR_PUBLISH_TESTING -DHC_DIRECT_SESSION_TESTING -DHC_OWNER_LOCK_INHERIT -ffunction-sections -fdata-sections -I "$owner" -I "$shared" -I "$base" -I "$crypto/include" -I "$crypto/library" \
    "$owner/test-direct-sync-binding.c" "$owner/direct-module-entry.c" "$owner/direct-player-config.c" "$owner/direct-save-binding.c" "$owner/direct-save-load.c" "$owner/direct-save-bound.c" \
    "$owner/direct-save-commit.c" "$owner/direct-save-pair.c" "$owner/direct-save-pair-publish.c" "$owner/direct-session.c" "$owner/direct-pending-session.c" \
    "$owner/direct-completed-session.c" "$owner/direct-save-inventory.c" "$owner/direct-save-pair-recovery.c" \
    "$owner/direct-save-monitor.c" "$owner/direct-save-handoff.c" "$owner/ram-trial-controls.c" "$owner/ram-trial-owner.c" "$owner/ram-trial-run.c" "$owner/ram-menu-lifecycle.c" \
    "$base/arguments.c" \
    "$shared/ram-menu-term.c" "$shared/stock-power-input.c" "$shared/stock-reset-input.c" "$shared/launch-request.c" "$shared/nonce-sequence.c" \
    "$base/autosave_target.c" "$base/autosave_publish.c" "$base/owned_directory.c" \
    "$crypto/library/sha256.c" "$crypto/library/platform_util.c" "$linker" -lpthread -o "$scratch/sync-binding"
  HC_SYNC_MODULE_DESKTOP="$scratch/sync/module.desktop" HC_SYNC_DIRECT_ENTRY="$scratch/sync/direct-entry" "$scratch/sync-binding" "$scratch/sync/profiles" "$scratch/sync/roms" "$scratch/sync/frame" "$rom_name"
  if [ "${HC_DIRECT_REMOUNT_TEST:-0}" = 1 ]; then
    python3 "$repo/scripts/check-snes-direct-remount.py" "$scratch/sync-binding" "$scratch/sync"
  fi
else
  "$scratch/binding"
fi
# shellcheck disable=SC2086
"$cc" $common -DHC_AUTOSAVE_TEST_INJECT -DHC_AUTOSAVE_OWNED_TESTING -DHC_DIRECT_BOUND_TESTING -DHC_DIRECT_PAIR_RECOVERY_TESTING -DHC_DIRECT_PAIR_PUBLISH_TESTING -DHC_DIRECT_COMMIT_TESTING -DHC_DIRECT_PENDING_TESTING -DHC_DIRECT_PENDING_COMMAND_TESTING -ffunction-sections -fdata-sections -I "$owner" -I "$shared" -I "$base" -I "$crypto/include" -I "$crypto/library" \
  "$owner/test-ram-menu-save-owner.c" "$owner/direct-pending-command.c" "$shared/ram-menu-term.c" "$owner/ram-menu-lifecycle.c" \
  "$owner/ram-trial-controls.c" "$owner/direct-save-monitor.c" "$owner/direct-save-handoff.c" "$owner/direct-save-binding.c" \
  "$owner/direct-save-load.c" "$owner/direct-save-bound.c" "$owner/direct-save-inventory.c" "$owner/direct-save-pair.c" "$owner/direct-save-pair-publish.c" "$owner/direct-save-pair-recovery.c" "$owner/direct-save-commit.c" "$owner/direct-pending-session.c" \
  "$shared/stock-power-input.c" "$shared/stock-reset-input.c" \
  "$base/autosave_target.c" "$base/autosave_publish.c" "$base/owned_directory.c" \
  "$shared/verified-launch.c" "$shared/launch-request.c" "$crypto/library/sha256.c" "$crypto/library/platform_util.c" \
  "$linker" -lpthread -o "$scratch/owner"
HC_DIRECT_PENDING_FIXTURE="$scratch/pending.bin" HC_DIRECT_PENDING_LIST_FIXTURE="$scratch/pending-list.bin" "$scratch/owner"
if [ "${HC_DIRECT_CHECK_SWIFT:-0}" = 1 ]; then
  (cd "$repo" && HC_DIRECT_PENDING_FIXTURE="$scratch/pending.bin" HC_DIRECT_PENDING_LIST_FIXTURE="$scratch/pending-list.bin" \
    swift test --build-system native --disable-sandbox --force-resolved-versions \
    --filter 'SNESDirectPendingSessionTests' > "$scratch/swift-pending.log" 2>&1) || { cat "$scratch/swift-pending.log"; exit 1; }
  for reader_test in readsCSessionRecordForTheSelectedGame readsBoundedPendingInventory; do
    grep -Fq "Test ${reader_test}() passed" "$scratch/swift-pending.log" || { cat "$scratch/swift-pending.log"; exit 1; }
  done
fi
if [ -n "${ZIG:-}" ]; then
  test "$("$ZIG" version)" = 0.17.0 || { printf '%s\n' 'ARM checks require Zig 0.17.0.' >&2; exit 1; }
  for source in direct-save-handoff.c direct-save-monitor.c direct-save-load.c direct-save-bound.c direct-save-binding.c direct-save-inventory.c direct-save-pair.c direct-save-pair-publish.c direct-save-pair-recovery.c direct-save-commit.c direct-session.c direct-completed-session.c direct-pending-session.c direct-pending-command.c direct-pending-main.c; do
    ZIG_GLOBAL_CACHE_DIR="$scratch/global-cache" ZIG_LOCAL_CACHE_DIR="$scratch/local-cache" \
      "$ZIG" cc -target arm-linux-musleabihf -std=c11 -Wall -Wextra -Werror \
      -I "$base" -I "$owner" -I "$shared" -I "$crypto/include" -I "$crypto/library" -c "$owner/$source" -o "$scratch/$source.o"
  done
  sh "$repo/scripts/build-snes-direct-recovery.sh" "$scratch/direct-recovery"
  ZIG_GLOBAL_CACHE_DIR="$scratch/global-cache" ZIG_LOCAL_CACHE_DIR="$scratch/local-cache" \
    "$ZIG" cc -target arm-linux-musleabihf -std=c11 -Wall -Wextra -Werror \
    -I "$shared" -c "$shared/nonce-sequence.c" -o "$scratch/nonce-sequence.o"
  ZIG_GLOBAL_CACHE_DIR="$scratch/global-cache" ZIG_LOCAL_CACHE_DIR="$scratch/local-cache" \
    "$ZIG" cc -target arm-linux-musleabihf -std=c11 -Wall -Wextra -Werror -DHC_OWNER_LOCK_INHERIT \
    -I "$owner" -I "$shared" -c "$owner/ram-trial-owner.c" -o "$scratch/locked-owner.o"
fi
printf '%s\n' 'Direct save candidate host checks passed; console recovery remains unverified.'
