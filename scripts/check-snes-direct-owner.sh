#!/bin/sh
# Rebuild the RAM-only owner exercised on the SNES. This does not install or
# launch it and does not establish production save or sync support.
set -eu
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
base="$repo/tools/snes-compatibility-launch"
source="$base/direct-owner"
shared="$base/experimental-console"
zig=${ZIG:-zig}
for file in ram-menu-signal-console-owner.c ram-menu-lifecycle.c ram-menu-transition-args.c ram-trial-owner.c ram-trial-controls.c ram-trial-run.c ram-trial-power.c ram-trial-power-state.c ram-trial-failure-watch.c; do
  test -f "$source/$file" || { printf 'Missing direct-owner source: %s\n' "$file" >&2; exit 1; }
done
test "$("$zig" version)" = 0.17.0 || { printf '%s\n' 'This reproducibility check requires Zig 0.17.0.' >&2; exit 1; }
scratch=$(mktemp -d "${TMPDIR:-/tmp}/hakchi-direct-owner.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT HUP INT TERM
ZIG_GLOBAL_CACHE_DIR="$scratch/global-cache" ZIG_LOCAL_CACHE_DIR="$scratch/local-cache" \
  "$zig" cc -target arm-linux-musleabihf -static -Os -s -std=c11 -Wall -Wextra -Werror \
  -I "$source" -I "$shared" -I "$base" \
  "$source/ram-menu-signal-console-owner.c" "$shared/ram-menu-term.c" \
  "$source/ram-menu-lifecycle.c" "$source/ram-menu-transition-args.c" \
  "$source/ram-trial-owner.c" "$source/ram-trial-controls.c" "$source/ram-trial-run.c" \
  "$source/ram-trial-power.c" "$source/ram-trial-power-state.c" "$source/ram-trial-failure-watch.c" \
  "$shared/stock-power-open.c" "$shared/stock-reset-discovery.c" "$shared/stock-power-input.c" \
  "$shared/stock-reset-input.c" "$base/transitions.c" -o "$scratch/trial-menu-owner"
if command -v shasum >/dev/null 2>&1; then
  digest=$(shasum -a 256 "$scratch/trial-menu-owner"); digest=${digest%% *}
else
  digest=$(sha256sum "$scratch/trial-menu-owner"); digest=${digest%% *}
fi
test "$digest" = ee131b2e5ab594cdd750b03109f4a6cb5dd220b0c976d70603c5a356e658fb66 || {
  printf '%s\n' 'The rebuilt owner differs from the console-tested binary.' >&2; exit 1;
}
if test "$(uname -s)" = Darwin; then
  "${CC:-clang}" -std=c11 -D_DARWIN_C_SOURCE -Wall -Wextra -Werror -fsanitize=address,undefined \
    -ffunction-sections -fdata-sections -I "$source" -I "$shared" -I "$base" \
    "$source/test-ram-menu-signal-owner.c" "$shared/ram-menu-term.c" "$source/ram-menu-lifecycle.c" \
    "$source/ram-trial-controls.c" "$shared/stock-power-input.c" "$shared/stock-reset-input.c" \
    -Wl,-dead_strip -o "$scratch/test-direct-owner"
  "$scratch/test-direct-owner"
fi
printf '%s\n' 'The rebuilt RAM-only owner matches the console-tested binary.'
