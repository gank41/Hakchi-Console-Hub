#!/bin/sh
# Build a read-only recovery inspector; this does not install it on a console.
set -eu
umask 077
test "$#" = 1 || { printf '%s\n' 'Usage: build-snes-direct-recovery.sh NEW_OUTPUT_FILE' >&2; exit 2; }
output=$1
test ! -e "$output" && test ! -L "$output" || { printf '%s\n' 'Output already exists.' >&2; exit 1; }
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
base="$repo/tools/snes-compatibility-launch"
owner="$base/direct-owner"
shared="$base/experimental-console"
crypto="$repo/vendor/mbedtls"
zig=${ZIG:-zig}
test "$("$zig" version)" = 0.17.0 || { printf '%s\n' 'Zig 0.17.0 is required.' >&2; exit 1; }
scratch=$(mktemp -d "${TMPDIR:-/tmp}/hakchi-direct-recovery.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT HUP INT TERM
ZIG_GLOBAL_CACHE_DIR="$scratch/global" ZIG_LOCAL_CACHE_DIR="$scratch/local" \
  "$zig" cc -target arm-linux-musleabihf -static -Os -s -std=c11 -Wall -Wextra -Werror \
  -ffunction-sections -fdata-sections -I "$base" -I "$owner" -I "$shared" -I "$crypto/include" -I "$crypto/library" \
  "$owner/direct-pending-main.c" "$owner/direct-pending-command.c" "$owner/direct-save-pair-recovery.c" "$owner/direct-save-inventory.c" \
  "$owner/direct-save-binding.c" "$shared/launch-request.c" "$crypto/library/sha256.c" "$crypto/library/platform_util.c" \
  -Wl,--gc-sections -lpthread -o "$scratch/direct-recovery"
if command -v shasum >/dev/null 2>&1; then
  digest=$(shasum -a 256 "$scratch/direct-recovery"); digest=${digest%% *}
else
  digest=$(sha256sum "$scratch/direct-recovery"); digest=${digest%% *}
fi
test "$digest" = 767b0921934f245b3dcfa11ec79ee7811699a3f8974daf8acaff0cf17615b3f9 || {
  printf '%s\n' "The recovery helper differs from the reviewed build (SHA-256: $digest)." >&2; exit 1;
}
( set -C; cat "$scratch/direct-recovery" > "$output" )
chmod 700 "$output"
printf '%s\n' 'Built the read-only SNES recovery inspector; nothing was installed.'
