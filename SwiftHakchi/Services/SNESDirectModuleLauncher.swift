import Foundation
import SwiftHakchiCore

/// The synced desktop supplies the game code and ROM. Clover adds
/// the game and save options. Bind both sources before opening the save.
enum SNESDirectModuleLauncher {
    static let path = SNESHakchiModuleRuntime.root + "/bin/direct-snes9x2010"
    static let entry = #"""
    #!/bin/sh
    set -eu
    set -f
    umask 077
    R=/mnt/swifthakchi
    B="$R/busybox"
    M="$R/hakchi-module"
    P="$M/bin/direct-snes9x2010"
    N=/var/lib/swifthakchi/snes-v2
    test "$#" -ge 2 && test "$#" -le 32
    title=$1
    shift
    object=${1##*/}
    test "$1" = "$N/objects/$object" && test "${#object}" = 68
    case "$object" in *.sfc|*.smc) ;; *) exit 1;; esac
    case "${object%.*}" in *[!a-f0-9]*) exit 1;; esac
    test "$("$B" readlink "/proc/$PPID/exe")" = /usr/bin/clover-mcp
    case "$title" in CLV-U-[A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]) ;; *) exit 1;; esac
    page=$("$B" sh "$R/menu-route")
    case "$page" in "$N"/menus/*/pages/[0-9][0-9][0-9]) ;; *) exit 1;; esac
    actual=$("$B" awk '/^GamesFolder = /{print substr($0,15);n++}END{if(n!=1)exit 1}' /usr/share/applications/clover-mcp.desktop)
    test "$page" = "$actual"
    desktop="$page/$title/$title.desktop"
    test -f "$desktop" && test ! -L "$desktop"
    "$B" awk -v game="$title" -v wanted="$P $title $1" '
      /^Code=/{if(substr($0,6)!=game)bad=1;c++}
      /^Exec=/{if(substr($0,6)!=wanted)bad=1;e++}
      /^Path=/{if(substr($0,6)!="/var/lib/clover/profiles/0/" game)bad=1;p++}
      END{exit !(c==1 && e==1 && p==1 && !bad)}' "$desktop"
    exec "$B" env -i HOME="$M/libretro" XDG_CONFIG_HOME="$M/libretro/.config" \
      PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=C LC_ALL=C USER=root MALI_NOCLEAR=1 \
      "$M/bin/direct-player" "$title" "$object" "$P" "$@"
    """# + "\n"
}
