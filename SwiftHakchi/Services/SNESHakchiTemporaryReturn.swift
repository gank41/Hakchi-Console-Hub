import Foundation
import SwiftHakchiCore

/// Candidate init wrapper for a temporary profile overlay. It restores the
/// existing profile mount before delegating to the normal menu wrapper.
/// Generating this script does not install or run it.
enum SNESHakchiTemporaryReturn {
    static func script(nonce: UUID, runtimeSHA256: String) throws -> String {
        guard SNESDataSnapshotChunk.isDigest(runtimeSHA256) else { throw SNESRuntimeBinding.failure() }
        return (#"""
        #!/bin/sh
        set -eu
        set -o pipefail
        set -f
        T=/tmp
        M=/mnt
        R=/mnt/swifthakchi
        B="$R/busybox"
        profile=/var/lib/clover/profiles/0
        game="$T/swifthakchi-hakchi-game-__NONCE__"
        source="$game/profiles"
        init=/etc/init.d/S81clover-mcp
        test "$#" = 1
        case "$1" in start|stop) ;; *) exit 1;; esac
        operation=$1
        directory() { test -d "$1" && test ! -L "$1" || return 1; test "$("$B" stat -c '%u' "$1")" = 0; }
        regular() { test -f "$1" && test ! -L "$1" || return 1; test "$("$B" stat -c '%u' "$1")" = 0 && test "$("$B" stat -c '%h' "$1")" = 1; }
        # A failed stat must never compare equal to another failed stat.
        same_stat() {
          _hc_stat_a=$("$B" stat -c "$1" "$2") || return 1
          _hc_stat_b=$("$B" stat -c "$1" "$3") || return 1
          case "$1" in
            %d) case "$_hc_stat_a" in ''|*[!0-9]*) return 1;; esac;;
            %d:%i) case "$_hc_stat_a" in *[!0-9:]*|:*|*:|*:*:*) return 1;; *:*) ;; *) return 1;; esac;;
            *) return 1;;
          esac
          test "$_hc_stat_a" = "$_hc_stat_b"
        }
        directory "$T"; directory "$M"; directory "$R"; directory "$game"; directory "$source"; directory "$profile"
        regular "$B"; regular "$R/runtime-files.sha256"; regular "$R/menu-wrapper"; regular "$R/temporary-game-return"; regular "$init"
        value=$("$B" sha256sum "$R/runtime-files.sha256"); test "${value%% *}" = __RUNTIME__
        "$B" sha256sum -c "$R/runtime-files.sha256" >/dev/null
        "$B" awk -v m="$M" '$2==m {n++;if($3!="tmpfs" || !index("," $4 ",",",rw,"))bad=1} END {exit !(n==1&&!bad)}' /proc/mounts
        same_stat '%d' "$R" "$M"
        same_stat '%d' "$source" "$T"
        # Only one return may inspect and remove the stacked mounts at a time.
        "$B" mkdir -m 0700 "$R/temporary-game-return.lock"
        cleanup() {
          result=$?; trap - EXIT
          "$B" rmdir "$R/temporary-game-return.lock" || :
          exit "$result"
        }
        trap cleanup EXIT
        mounts=$("$B" awk -v t="$T" -v p="$profile" -v i="$init" '
          $2==t {a++;if($3!="tmpfs")bad=1}
          $2==p {b++;if($3!="tmpfs")bad=1}
          $2==i {c++;if($3!="tmpfs")bad=1}
          END {if(a!=1 || bad)exit 1;print b+0, c+0}' /proc/mounts)
        set -- $mounts; test "$#" = 2
        profile_mounted=$1; init_mounts=$2
        case "$profile_mounted:$init_mounts" in 1:2|1:1|0:2|0:1) ;; *) exit 1;; esac
        if test "$profile_mounted" = 1; then
          same_stat '%d:%i' "$profile" "$source"
        else
          directory /var/lib
          same_stat '%d' "$profile" /var/lib
        fi
        if test "$init_mounts" = 2; then
          same_stat '%d:%i' "$init" "$R/temporary-game-return"
        else
          same_stat '%d:%i' "$init" "$R/menu-wrapper"
        fi
        # Keep the temporary profile mounted while the game is still stopping.
        # A normal shutdown clears these memory-backed mounts on the next boot.
        if test "$operation" = stop; then
          "$B" sh "$R/menu-wrapper" stop
          exit 0
        fi
        for program in canoe-shvc clover-canoe-shvc kachikachi clover-kachikachi retroarch hc-snes-superv trial-menu-owne trial-menu-owner trial-owner retroarch-clove retroarch-clover retroarch-clover-child snes9x2010; do
          if _hc_pid_output=$("$B" pidof "$program" 2>/dev/null); then
            exit 1
          else
            _hc_pid_status=$?; test "$_hc_pid_status" = 1 && test -z "$_hc_pid_output" || exit 1
          fi
        done
        if test "$profile_mounted" = 1; then "$B" umount "$profile"; fi
        "$B" awk -v p="$profile" '$2==p {n++} END {exit n!=0}' /proc/mounts
        directory /var/lib; directory "$profile"
        same_stat '%d' "$profile" /var/lib
        if test "$init_mounts" = 2; then "$B" umount "$init"; fi
        "$B" awk -v i="$init" '$2==i {n++;if($3!="tmpfs")bad=1} END {exit !(n==1 && !bad)}' /proc/mounts
        regular "$init"; regular "$R/menu-wrapper"
        same_stat '%d:%i' "$init" "$R/menu-wrapper"
        "$B" sha256sum -c "$R/runtime-files.sha256" >/dev/null
        "$B" sh "$R/menu-wrapper" "$operation"
        """# + "\n").replacingOccurrences(of: "__NONCE__", with: nonce.uuidString)
            .replacingOccurrences(of: "__RUNTIME__", with: runtimeSHA256)
    }
}
