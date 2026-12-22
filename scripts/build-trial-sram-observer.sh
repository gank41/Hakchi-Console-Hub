#!/usr/bin/env bash
set -euo pipefail

# Build the pinned diagnostic used only by the disposable SNES trial. It is
# not the production compatibility player and does not publish saved games.
if [[ $# != 1 || "$1" != /* || -e "$1" || -L "$1" ]]; then
  printf 'Give a new absolute output path. Existing files are not replaced.\n' >&2
  exit 2
fi
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
zig="${HAKCHI_ZIG:-zig}"
[[ "$("$zig" version)" == 0.17.0 ]] || { printf 'Zig 0.17.0 is required.\n' >&2; exit 2; }
scratch="$(mktemp -d "${TMPDIR:-/tmp}/hakchi-sram-observer.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
cd -- "$repo"
"$zig" cc -target arm-linux-musleabihf -static -s -std=c11 -O2 -Wall -Wextra -Werror \
  -Ivendor/mbedtls/include -Ivendor/mbedtls/library \
  tools/snes-compatibility-launch/trial_profile_command.c \
  tools/snes-compatibility-launch/trial_profile_inspector.c \
  tools/snes-compatibility-launch/trial_sram_observer.c \
  vendor/mbedtls/library/sha256.c vendor/mbedtls/library/platform_util.c -o "$scratch/reader"
actual="$(shasum -a 256 "$scratch/reader")"
[[ "${actual%% *}" == 8882bbe7e26567e5a2dfe85c870ed10130467f828aafea7f2192569a92e28f34 ]] || {
  printf 'The compiled diagnostic differs from the reviewed version.\n' >&2; exit 1;
}
set -C
: > "$1"
set +C
cat "$scratch/reader" > "$1"
chmod 700 "$1"
printf 'Created the memory-trial diagnostic at %s\n' "$1"
