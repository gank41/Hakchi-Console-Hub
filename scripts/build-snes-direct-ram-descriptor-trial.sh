#!/bin/sh
# Build a separate, disposable RAM-only experiment. It is not the sync owner.
set -eu
test "$#" = 1 || { printf '%s\n' 'Usage: build-snes-direct-ram-descriptor-trial.sh NEW_OUTPUT_FILE' >&2; exit 2; }
output=$1
test ! -e "$output" && test ! -L "$output" || { printf '%s\n' 'Output already exists.' >&2; exit 1; }
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
base="$repo/tools/snes-compatibility-launch"
source="$base/direct-owner"
shared="$base/experimental-console"
zig=${ZIG:-zig}
test "$("$zig" version)" = 0.17.0 || { printf '%s\n' 'Zig 0.17.0 is required.' >&2; exit 1; }
scratch=$(mktemp -d "${TMPDIR:-/tmp}/hakchi-direct-fd-trial.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT HUP INT TERM
ZIG_GLOBAL_CACHE_DIR="$scratch/global" ZIG_LOCAL_CACHE_DIR="$scratch/local" \
  "$zig" cc -target arm-linux-musleabihf -static -Os -s -std=c11 -Wall -Wextra -Werror \
  -DHC_OWNER_LOCK_INHERIT -DHC_RAM_PROCFD_TRIAL -ffunction-sections -fdata-sections \
  -I "$source" -I "$shared" -I "$base" -I "$repo/vendor/mbedtls/include" -I "$repo/vendor/mbedtls/library" \
  "$source/ram-menu-signal-console-owner.c" "$shared/ram-menu-term.c" \
  "$source/ram-menu-lifecycle.c" "$source/ram-menu-transition-args.c" "$source/ram-trial-owner.c" \
  "$source/ram-trial-controls.c" "$source/ram-trial-run.c" "$source/ram-trial-power.c" \
  "$source/ram-trial-power-state.c" "$source/ram-trial-failure-watch.c" "$source/direct-player-config.c" \
  "$shared/stock-power-open.c" "$shared/stock-reset-discovery.c" "$shared/stock-power-input.c" \
  "$shared/stock-reset-input.c" "$shared/verified-launch.c" "$base/transitions.c" \
  "$repo/vendor/mbedtls/library/sha256.c" "$repo/vendor/mbedtls/library/platform_util.c" \
  -Wl,--gc-sections -o "$scratch/owner"
if command -v shasum >/dev/null 2>&1; then
  digest=$(shasum -a 256 "$scratch/owner"); digest=${digest%% *}
else
  digest=$(sha256sum "$scratch/owner"); digest=${digest%% *}
fi
test "$digest" = d45f6a605983fb03d222435083e657607fccfa1fb5f37ae2aa3a6b414561570d || {
  printf '%s\n' "The descriptor trial binary differs from the reviewed build (SHA-256: $digest)." >&2; exit 1;
}
( set -C; cat "$scratch/owner" > "$output" )
chmod 700 "$output"
printf '%s\n' 'Built the reviewed RAM-only descriptor trial; nothing was installed.'
