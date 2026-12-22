import Foundation
import SwiftHakchiCore

/// Candidate memory-only mount transaction. The caller must first stop the
/// verified menu manager. This script does not start a menu or authorize USB.
enum SNESHakchiTemporaryMount {
    static func script(nonce: UUID, runtimeSHA256: String) throws -> String {
        guard SNESDataSnapshotChunk.isDigest(runtimeSHA256) else { throw SNESRuntimeBinding.failure() }
        let returnSHA256 = BackupManifest.digest(Data(try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: runtimeSHA256).utf8))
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
        directory "$T"; directory "$M"; directory "$R"; directory "$game"; directory "$source"; directory "$profile"; directory /var/lib
        regular "$B"; regular "$R/runtime-files.sha256"; regular "$R/menu-wrapper"; regular "$game/return"; regular "$init"
        value=$("$B" sha256sum "$R/runtime-files.sha256"); test "${value%% *}" = __RUNTIME__
        "$B" sha256sum -c "$R/runtime-files.sha256" >/dev/null
        value=$("$B" sha256sum "$game/return"); test "${value%% *}" = __RETURN__
        "$B" awk -v m="$M" '$2==m {n++;if($3!="tmpfs" || !index("," $4 ",",",rw,"))bad=1} END {exit !(n==1&&!bad)}' /proc/mounts
        same_stat '%d' "$R" "$M"
        same_stat '%d' "$source" "$T"
        "$B" mkdir -m 0700 "$R/temporary-game-return.lock"
        profile_attempted=0; init_attempted=0; copied=0
        cleanup() {
          result=$?; trap - EXIT
          if test "$result" != 0; then
            if test "$init_attempted" = 1 && "$B" awk -v i="$init" '$2==i {n++} END {exit n!=2}' /proc/mounts &&
               same_stat '%d:%i' "$init" "$R/temporary-game-return"; then
              "$B" umount "$init" || :
            fi
            if test "$profile_attempted" = 1 && "$B" awk -v p="$profile" '$2==p {n++} END {exit n!=1}' /proc/mounts &&
               same_stat '%d:%i' "$profile" "$source"; then
              "$B" umount "$profile" || :
            fi
            if test "$copied" = 1 && regular "$R/temporary-game-return" &&
               "$B" awk -v p="$profile" -v i="$init" '$2==p {pcount++} $2==i {icount++} END {exit !(pcount==0 && icount==1)}' /proc/mounts; then
              if value=$("$B" sha256sum "$R/temporary-game-return"); then
                if test "${value%% *}" = __RETURN__; then "$B" rm "$R/temporary-game-return" || :; fi
              fi
            fi
          fi
          "$B" rmdir "$R/temporary-game-return.lock" || :
          exit "$result"
        }
        trap cleanup EXIT
        "$B" awk -v t="$T" -v p="$profile" -v i="$init" '
          $2==t {a++;if($3!="tmpfs")bad=1}
          $2==p {b++}
          $2==i {c++;if($3!="tmpfs")bad=1}
          END {exit !(a==1 && b==0 && c==1 && !bad)}' /proc/mounts
        same_stat '%d' "$profile" /var/lib
        same_stat '%d:%i' "$init" "$R/menu-wrapper"
        for program in clover-mcp ReedPlayer-Clover canoe-shvc clover-canoe-shvc kachikachi clover-kachikachi retroarch hc-snes-superv trial-menu-owne trial-menu-owner trial-owner retroarch-clove retroarch-clover retroarch-clover-child snes9x2010; do
          if _hc_pid_output=$("$B" pidof "$program" 2>/dev/null); then
            exit 1
          else
            _hc_pid_status=$?; test "$_hc_pid_status" = 1 && test -z "$_hc_pid_output" || exit 1
          fi
        done
        test ! -e "$R/temporary-game-return" && test ! -L "$R/temporary-game-return" || exit 1
        set -C; exec 7> "$R/temporary-game-return"; set +C
        copied=1
        "$B" cat "$game/return" >&7
        exec 7>&-
        regular "$R/temporary-game-return"
        value=$("$B" sha256sum "$R/temporary-game-return"); test "${value%% *}" = __RETURN__
        "$B" chmod 0700 "$R/temporary-game-return"
        profile_attempted=1
        "$B" mount --bind "$source" "$profile"
        "$B" awk -v p="$profile" '$2==p {n++;if($3!="tmpfs")bad=1} END {exit !(n==1&&!bad)}' /proc/mounts
        same_stat '%d:%i' "$profile" "$source"
        init_attempted=1
        "$B" mount --bind "$R/temporary-game-return" "$init"
        "$B" awk -v i="$init" '$2==i {n++;if($3!="tmpfs")bad=1} END {exit !(n==2&&!bad)}' /proc/mounts
        same_stat '%d:%i' "$init" "$R/temporary-game-return"
        """# + "\n").replacingOccurrences(of: "__NONCE__", with: nonce.uuidString)
            .replacingOccurrences(of: "__RUNTIME__", with: runtimeSHA256)
            .replacingOccurrences(of: "__RETURN__", with: returnSHA256)
    }
}
