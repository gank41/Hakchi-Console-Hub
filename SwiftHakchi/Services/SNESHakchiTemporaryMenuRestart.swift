import Foundation
import SwiftHakchiCore

/// Candidate second half of a RAM-only handoff. It expects the checked
/// temporary mounts and a stopped menu; it does not stop the running menu.
enum SNESHakchiTemporaryMenuRestart {
    static func script(nonce: UUID, runtimeSHA256: String) throws -> String {
        guard SNESDataSnapshotChunk.isDigest(runtimeSHA256) else { throw SNESRuntimeBinding.failure() }
        let returnHash = BackupManifest.digest(Data(try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: runtimeSHA256).utf8))
        return (#"""
        #!/bin/sh
        set -eu
        set -o pipefail
        set -f
        umask 077
        T=/tmp
        M=/mnt
        P=/proc
        R=/mnt/swifthakchi
        B="$R/busybox"
        game="$T/swifthakchi-hakchi-game-__NONCE__"
        profile=/var/lib/clover/profiles/0
        init=/etc/init.d/S81clover-mcp
        config=/usr/share/applications/clover-mcp.desktop
        pending="$R/mcp-trial-pending"
        test "$#" = 2
        old_mcp=$1; daemon=$2
        case "$old_mcp:$daemon" in *[!0-9:]*|:*|*:) exit 1;; esac
        test "$old_mcp" -gt 1 && test "$daemon" -gt 1 && test "$old_mcp" != "$daemon"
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
        # A successful empty response and an unexpected failure are unknown,
        # not evidence that a process has exited.
        lookup_pid() {
          if _hc_lookup=$("$B" pidof "$1" 2>/dev/null); then
            test -n "$_hc_lookup" || return 1
            printf '%s' "$_hc_lookup"
          else
            _hc_lookup_status=$?; test "$_hc_lookup_status" = 1 && test -z "$_hc_lookup" || return 1
          fi
        }
        absent() {
          if _hc_pid_output=$("$B" pidof "$1" 2>/dev/null); then return 1
          else _hc_pid_status=$?; test "$_hc_pid_status" = 1 && test -z "$_hc_pid_output"; fi
        }
        no_game() {
          for program in canoe-shvc clover-canoe-shvc kachikachi clover-kachikachi retroarch hc-snes-superv trial-menu-owne trial-menu-owner trial-owner retroarch-clove retroarch-clover retroarch-clover-child snes9x2010; do
            if _hc_pid_output=$("$B" pidof "$program" 2>/dev/null); then
              return 1
            else
              _hc_pid_status=$?; test "$_hc_pid_status" = 1 && test -z "$_hc_pid_output" || return 1
            fi
          done
        }
        quiet() { no_game && absent clover-mcp && absent ReedPlayer-Clover; }
        process_token() {
          test "$("$B" readlink -f "$P/$1/exe")" = "/usr/bin/$2" || return 1
          "$B" awk -v pid="$1" -v name="$2" '$1==pid && $2=="(" substr(name,1,15) ")" && $4~/^[0-9]+$/ && $22~/^[0-9]+$/ {print $4 ":" $22;n++} END {if(n!=1)exit 1}' "$P/$1/stat"
        }
        framebuffer() (
          set +f
          count=0; found=0
          for descriptor in "$P/$ui"/fd/*; do
            count=$((count+1)); test "$count" -le 64 || return 1
            value=$("$B" readlink -f "$descriptor" 2>/dev/null) || continue
            test "$value" != /dev/fb0 || found=1
          done
          test "$found" = 1
        )
        validate_partial_ui() {
          _hc_ui=$(lookup_pid ReedPlayer-Clover) || return 1
          test "$_hc_ui" = "$ui" || return 1
          current_ui=$(process_token "$ui" ReedPlayer-Clover) || return 1
          test "${current_ui#*:}" = "${ui_token#*:}" || return 1
          case "${current_ui%%:*}" in 1|"$partial") ;; *) return 1;; esac
          return 0
        }
        stop_partial_ui() {
          if absent ReedPlayer-Clover; then return 0; fi
          validate_partial_ui && no_game && absent clover-mcp || return 1
          if ! "$B" kill -TERM "$ui"; then
            if ! absent ReedPlayer-Clover; then
              validate_partial_ui && no_game && absent clover-mcp || return 1
              "$B" kill -TERM "$ui" || return 1
            fi
          fi
          for attempt in 1 2 3 4 5; do if absent ReedPlayer-Clover; then return 0; fi; "$B" sleep 1; done
          validate_partial_ui && no_game && absent clover-mcp || return 1
          "$B" kill -KILL "$ui" || return 1
          for attempt in 1 2 3 4 5; do if absent ReedPlayer-Clover; then return 0; fi; "$B" sleep 1; done
          return 1
        }
        stop_orphan() {
          partial=''
          ui=$(lookup_pid ReedPlayer-Clover) || return 1
          test -n "$ui" || { quiet; return; }
          case "$ui" in *[!0-9]*) return 1;; esac
          test "$ui" -gt 1 && test "$ui" != "$old_mcp" && test "$ui" != "$daemon" && test "$ui" != "$$" || return 1
          ui_token=$(process_token "$ui" ReedPlayer-Clover) || return 1
          test "${ui_token%%:*}" = 1 && framebuffer && no_game && absent clover-mcp || return 1
          stop_partial_ui && quiet
        }
        recover_manager_gone() {
          no_game && absent clover-mcp || return 1
          if test "$ui_authenticated" = 1; then stop_partial_ui && quiet; else stop_orphan; fi
        }
        stop_partial() {
          test "$start_attempted" = 1 && no_game || return 1
          ui_authenticated=0
          partial=$(lookup_pid clover-mcp) || return 1
          if test -z "$partial"; then stop_orphan; return; fi
          case "$partial" in *[!0-9]*) return 1;; esac
          test "$partial" -gt 1 && test "$partial" != "$old_mcp" && test "$partial" != "$daemon" && test "$partial" != "$$" || return 1
          partial_token=$(process_token "$partial" clover-mcp) || { recover_manager_gone; return; }
          test "${partial_token%%:*}" = 1 || { recover_manager_gone; return; }
          ui=$(lookup_pid ReedPlayer-Clover) || return 1
          if test -n "$ui"; then
            case "$ui" in *[!0-9]*) return 1;; esac
            test "$ui" -gt 1 && test "$ui" != "$partial" && test "$ui" != "$daemon" && test "$ui" != "$$" || return 1
            if ui_token=$(process_token "$ui" ReedPlayer-Clover) && test "${ui_token%%:*}" = "$partial" && framebuffer; then
              ui_authenticated=1
            else
              if absent clover-mcp; then recover_manager_gone; return; fi
              absent ReedPlayer-Clover || return 1
              ui=''
            fi
          fi
          no_game && _hc_current_mcp=$(lookup_pid clover-mcp) && test "$_hc_current_mcp" = "$partial" && test "$(process_token "$partial" clover-mcp)" = "$partial_token" || { recover_manager_gone; return; }
          observed_ui=$(lookup_pid ReedPlayer-Clover) || return 1
          if test "$observed_ui" != "$ui"; then
            test -z "$observed_ui" || return 1
            ui=''; ui_authenticated=0
          fi
          if test -n "$ui" && ! validate_partial_ui; then
            if absent clover-mcp; then recover_manager_gone; return; fi
            absent ReedPlayer-Clover || return 1
            ui=''; ui_authenticated=0
          fi
          no_game && _hc_current_mcp=$(lookup_pid clover-mcp) && test "$_hc_current_mcp" = "$partial" && test "$(process_token "$partial" clover-mcp)" = "$partial_token" || { recover_manager_gone; return; }
          _hc_current_ui=$(lookup_pid ReedPlayer-Clover) || return 1
          test "$_hc_current_ui" = "$ui" || return 1
          "$B" kill -KILL "$partial" || { recover_manager_gone; return; }
          for attempt in 1 2 3 4 5; do if absent clover-mcp; then break; fi; "$B" sleep 1; done
          absent clover-mcp || return 1
          if test -n "$ui"; then stop_partial_ui || return 1; fi
          quiet
        }
        directory "$T"; directory "$M"; directory "$R"; directory "$game"; directory "$game/menu"; directory "$game/profiles"; directory "$profile"
        regular "$B"; regular "$R/runtime-files.sha256"; regular "$R/menu-wrapper"; regular "$R/original-menu-init"
        regular "$R/temporary-game-return"; regular "$R/mcp-template"; regular "$init"; regular "$config"
        value=$("$B" sha256sum "$R/runtime-files.sha256"); test "${value%% *}" = __RUNTIME__
        "$B" sha256sum -c "$R/runtime-files.sha256" >/dev/null
        value=$("$B" sha256sum "$R/temporary-game-return"); test "${value%% *}" = __RETURN__
        value=$("$B" sha256sum "$R/mcp-template"); test "${value%% *}" = __TEMPLATE__
        config_mounts=$("$B" awk -v t="$T" -v m="$M" -v p="$profile" -v i="$init" -v c="$config" '
          $2==t {a++;if($3!="tmpfs")bad=1}
          $2==m {b++;if($3!="tmpfs" || !index("," $4 ",",",rw,"))bad=1}
          $2==p {d++;if($3!="tmpfs")bad=1}
          $2==i {e++;if($3!="tmpfs")bad=1}
          $2==c {f++;if($3!="tmpfs")bad=1}
          END {if(!(a==1 && b==1 && d==1 && e==2 && f<=1 && !bad))exit 1;print f+0}' /proc/mounts)
        same_stat '%d' "$R" "$M"
        same_stat '%d' "$game/profiles" "$T"
        same_stat '%d:%i' "$profile" "$game/profiles"
        same_stat '%d:%i' "$init" "$R/temporary-game-return"
        config_matches() {
          regular "$config" || return 1
          "$B" awk -v c="$config" -v wanted="$config_mounts" '$2==c {n++;if($3!="tmpfs")bad=1} END {exit !(n==wanted && !bad)}' /proc/mounts || return 1
          if test "$config_mounts" = 1; then
            regular "$R/mcp-selected" || return 1
            same_stat '%d:%i' "$config" "$R/mcp-selected"
          else
            value=$("$B" sha256sum "$config"); test "${value%% *}" = __TEMPLATE__
            if test -e "$R/mcp-selected" || test -L "$R/mcp-selected"; then regular "$R/mcp-selected" || return 1; fi
          fi
        }
        config_matches
        quiet
        "$B" mkdir -m 0700 "$R/menu-change.lock"
        armed=0; created=0; start_attempted=0
        cleanup() {
          result=$?; trap - EXIT
          if test "$created" = 1 && regular "$pending"; then "$B" rm "$pending" || :; fi
          if test "$result" != 0 && test "$armed" = 1; then
            if ! quiet; then stop_partial || :; fi
            if quiet; then "$B" sh "$R/temporary-game-return" start || :; fi
          fi
          "$B" rmdir "$R/menu-change.lock" || :
          exit "$result"
        }
        trap cleanup EXIT
        test ! -e "$pending" && test ! -L "$pending" || exit 1
        set -C; exec 7> "$pending"; set +C; created=1
        "$B" awk -v folder="$game/menu" '$0=="GamesFolder = /usr/share/games" {print "GamesFolder = " folder;n++;next}{print}END{if(n!=1)exit 1}' "$R/mcp-template" >&7
        exec 7>&-
        regular "$pending"; "$B" chmod 0600 "$pending"
        value=$("$B" sha256sum "$pending"); pending_hash=${value%% *}
        quiet
        config_matches
        armed=1
        if test "$config_mounts" = 1; then "$B" umount "$config"; fi
        "$B" mv -f "$pending" "$R/mcp-selected"; created=0
        regular "$R/mcp-selected"
        value=$("$B" sha256sum "$R/mcp-selected"); test "${value%% *}" = "$pending_hash"
        "$B" mount --bind "$R/mcp-selected" "$config"
        "$B" awk -v c="$config" '$2==c {n++;if($3!="tmpfs")bad=1} END {exit !(n==1&&!bad)}' /proc/mounts
        same_stat '%d:%i' "$config" "$R/mcp-selected"
        start_attempted=1
        (ulimit -f unlimited; "$B" sh -e "$R/original-menu-init" start) </dev/null >/dev/null 2>&1
        ready=0
        for attempt in 1 2 3 4 5 6 7 8 9 10; do
          next=$(lookup_pid clover-mcp) || exit 1
          case "$next" in ''|*[!0-9]*) ;; *)
            if test "$next" -gt 1 && test "$next" != "$old_mcp" && test "$next" != "$daemon" &&
               test "$("$B" readlink -f "$P/$next/exe")" = /usr/bin/clover-mcp; then ready=1; break; fi;; esac
          "$B" sleep 1
        done
        test "$ready" = 1
        value=$("$B" sha256sum "$config"); test "${value%% *}" = "$pending_hash"
        """# + "\n").replacingOccurrences(of: "__NONCE__", with: nonce.uuidString)
            .replacingOccurrences(of: "__RUNTIME__", with: runtimeSHA256)
            .replacingOccurrences(of: "__RETURN__", with: returnHash)
            .replacingOccurrences(of: "__TEMPLATE__", with: SNESMenuAdapterScripts.mcpDesktopSHA256)
    }
}
