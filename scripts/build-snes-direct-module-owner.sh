#!/bin/sh
# Build the static player entry for the versioned Hakchi module.
set -eu
test "$#" = 1 && test ! -e "$1" && test ! -L "$1" || { echo "Choose a new output file." >&2; exit 2; }
output=$1
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
base="$repo/tools/snes-compatibility-launch"
src="$base/direct-owner"
shared="$base/experimental-console"
crypto="$repo/vendor/mbedtls"
zig=${ZIG:-zig}
test "$("$zig" version)" = 0.17.0
scratch=$(mktemp -d "${TMPDIR:-/tmp}/hakchi-module-owner.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
export ZIG_GLOBAL_CACHE_DIR=${ZIG_GLOBAL_CACHE_DIR:-"$scratch/global"} ZIG_LOCAL_CACHE_DIR=${ZIG_LOCAL_CACHE_DIR:-"$scratch/local"}
set --
for unit in ram-menu-signal-console-owner ram-menu-lifecycle ram-trial-controls ram-trial-owner ram-trial-run ram-trial-power-state direct-module-entry direct-player-config direct-session direct-completed-session direct-pending-session direct-save-binding direct-save-bound direct-save-commit direct-save-handoff direct-save-inventory direct-save-load direct-save-monitor direct-save-pair direct-save-pair-publish direct-save-pair-recovery; do
  set -- "$@" "$src/$unit.c"
done
for unit in nonce-sequence launch-request ram-menu-term stock-power-open stock-power-input stock-reset-discovery stock-reset-input; do
  set -- "$@" "$shared/$unit.c"
done
"$zig" cc -target arm-linux-musleabihf -static -Os -s -std=c11 -Wall -Wextra -Werror -Wno-unused-function \
  -DHC_OWNER_LOCK_INHERIT -DHC_DIRECT_SESSION_MONITOR_CANDIDATE -DHC_DIRECT_MODULE_OWNER \
  -ffunction-sections -fdata-sections -I "$src" -I "$shared" -I "$base" -I "$crypto/include" -I "$crypto/library" \
  "$@" "$base/arguments.c" "$base/transitions.c" "$base/autosave_publish.c" "$base/autosave_target.c" "$base/owned_directory.c" \
  "$crypto/library/sha256.c" "$crypto/library/platform_util.c" -Wl,--gc-sections -lpthread -o "$scratch/owner"
if command -v shasum >/dev/null 2>&1; then
  checksum=$(shasum -a 256 "$scratch/owner")
else
  checksum=$(sha256sum "$scratch/owner")
fi
test "${checksum%% *}" = d38e15bc25c13da932362506aadf2bb47b996ba9a33e2d3bcb9dc70de06986e9 || { echo "The direct player differs from its reviewed build (${checksum%% *})." >&2; exit 1; }
(umask 077; set -C; cat "$scratch/owner" > "$output")
chmod 700 "$output"
