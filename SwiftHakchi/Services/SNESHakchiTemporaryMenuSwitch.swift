import Foundation
import SwiftHakchiCore

/// A memory-only trial transition. This is not an installed-game sync and
/// must be dispatched only for the same verified temporary boot and console.
enum SNESHakchiTemporaryMenuSwitch {
    struct Request: Sendable {
        let script: String, receipt: Data
        func requireReceipt(_ raw: Data) throws { guard raw == receipt else { throw SNESRuntimeBinding.failure() } }
    }
    static func prepare(menu: SNESLibraryMenu, code: String, nonce: UUID, stageChallenge: UUID, stageReceipt: Data,
                        expected: SNESStartupTrialExpectation, mcpPID: Int, daemonPID: Int, challenge: UUID,
                        direct: SNESHakchiTemporaryGameHandoff.DirectProof? = nil) throws -> Request {
        guard mcpPID > 1, daemonPID > 1, mcpPID != daemonPID else { throw SNESRuntimeBinding.failure() }
        let inspection = try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: code, nonce: nonce,
            stageChallenge: stageChallenge, stageReceipt: stageReceipt, expected: expected, challenge: UUID(), direct: direct)
        let returnHash = BackupManifest.digest(Data(try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: expected.runtimeSHA256).utf8))
        let directBinding = direct.map { "DIRECT_SHA256=\(BackupManifest.digest($0.receipt))\n" } ?? ""
        let receipt = "SWIFTHAKCHI_SNES_TEMPORARY_MENU_SWITCH_V1\nCHALLENGE=\(challenge.uuidString)\nNONCE=\(nonce.uuidString)\n\(directBinding)END\n"
        let begin = "#!/bin/sh\nset -eu\nset -o pipefail\nset -f\n(\n" + inspection.script + ") >/dev/null\n"
        let body = #"""
        R=/mnt/swifthakchi
        B="$R/busybox"
        P=/proc
        T=/tmp
        game="$T/swifthakchi-hakchi-game-__NONCE__"
        profile=/var/lib/clover/profiles/0
        init=/etc/init.d/S81clover-mcp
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
        absent() {
          if _hc_pid_output=$("$B" pidof "$1" 2>/dev/null); then
            return 1
          else
            _hc_pid_status=$?; test "$_hc_pid_status" = 1 && test -z "$_hc_pid_output"
          fi
        }
        no_game() {
          for program in canoe-shvc clover-canoe-shvc kachikachi clover-kachikachi retroarch hc-snes-superv trial-menu-owne trial-menu-owner trial-owner retroarch-clove retroarch-clover retroarch-clover-child snes9x2010; do
            absent "$program" || return 1
          done
        }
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
        validate_ui() {
          _hc_ui=$("$B" pidof ReedPlayer-Clover) || return 1
          test "$_hc_ui" = "$ui" || return 1
          current_ui=$(process_token "$ui" ReedPlayer-Clover) || return 1
          test "${current_ui#*:}" = "${ui_token#*:}" || return 1
          case "${current_ui%%:*}" in 1|"$mcp") ;; *) return 1;; esac
          return 0
        }
        stop_ui() {
          if absent ReedPlayer-Clover; then return 0; fi
          if ! validate_ui; then absent ReedPlayer-Clover; return; fi
          no_game || return 1
          if ! "$B" kill -TERM "$ui"; then absent ReedPlayer-Clover; return; fi
          for attempt in 1 2 3 4 5; do if absent ReedPlayer-Clover; then return 0; fi; "$B" sleep 1; done
          if ! validate_ui; then absent ReedPlayer-Clover; return; fi
          no_game || return 1
          absent clover-mcp || return 1
          "$B" kill -KILL "$ui" || return 1
          for attempt in 1 2 3 4 5; do if absent ReedPlayer-Clover; then return 0; fi; "$B" sleep 1; done
          return 1
        }
        "$B" mkdir -m 0700 "$R/menu-change.lock"
        attempted=0; lock_owned=1
        cleanup() {
          result=$?; trap - EXIT
          if test "$lock_owned" = 1; then "$B" rmdir "$R/menu-change.lock" || :; fi
          if test "$result" != 0 && test "$attempted" = 1 && no_game &&
             absent clover-mcp; then
            stop_ui || :
          fi
          if test "$result" != 0 && test "$attempted" = 1 && no_game &&
             absent clover-mcp && absent ReedPlayer-Clover; then
            recovered=0
            if regular "$R/temporary-game-return"; then
              if value=$("$B" sha256sum "$R/temporary-game-return"); then
                if test "${value%% *}" = __RETURN__ && "$B" sh "$R/temporary-game-return" start; then recovered=1; fi
              fi
            fi
            if test "$recovered" = 0 && no_game && absent clover-mcp &&
                 absent ReedPlayer-Clover &&
                 "$B" awk -v p="$profile" -v i="$init" '$2==p {a++} $2==i {b++;if($3!="tmpfs")bad=1} END {exit !(a==0 && b==1 && !bad)}' /proc/mounts &&
                 regular "$init" && regular "$R/menu-wrapper" &&
                 same_stat '%d:%i' "$init" "$R/menu-wrapper"; then
              "$B" sh "$R/menu-wrapper" start || :
            fi
          fi
          exit "$result"
        }
        trap cleanup EXIT
        """# + "\n(\n" + inspection.script + ") >/dev/null\n" + #"""
        regular "$R/daemon.pid"
        daemon=$("$B" cat "$R/daemon.pid"); test "$daemon" = __DAEMON__
        test "$("$B" readlink -f "$P/$daemon/exe")" = "$R/ld-linux-armhf.so.3"
        mcp=$("$B" pidof clover-mcp); test "$mcp" = __MCP__
        ui=$("$B" pidof ReedPlayer-Clover)
        case "$ui" in ''|*[!0-9]*) exit 1;; esac
        test "$ui" -gt 1 && test "$ui" != "$mcp" && test "$ui" != "$daemon" && test "$ui" != "$$"
        mcp_token=$(process_token "$mcp" clover-mcp); test "${mcp_token%%:*}" = 1
        ui_token=$(process_token "$ui" ReedPlayer-Clover); test "${ui_token%%:*}" = "$mcp"
        framebuffer
        no_game
        test "$("$B" pidof clover-mcp)" = "$mcp" && test "$("$B" pidof ReedPlayer-Clover)" = "$ui"
        test "$(process_token "$mcp" clover-mcp)" = "$mcp_token" && test "$(process_token "$ui" ReedPlayer-Clover)" = "$ui_token"
        framebuffer
        # TERM on the original manager powers off the console.
        attempted=1
        "$B" kill -KILL "$mcp"
        for attempt in 1 2 3 4 5; do if absent clover-mcp; then break; fi; "$B" sleep 1; done
        absent clover-mcp
        stop_ui
        no_game
        "$B" sh "$game/mount"
        # The restart script serializes its own menu-configuration change.
        # Relinquish cleanup ownership before release; another process may
        # acquire the same pathname immediately after rmdir succeeds.
        lock_owned=0
        "$B" rmdir "$R/menu-change.lock"
        "$B" sh "$game/restart" "$mcp" "$daemon"
        printf '__RECEIPT__'
        """#
        var script = begin + body
        for (key, value) in [("__NONCE__", nonce.uuidString), ("__RETURN__", returnHash), ("__DAEMON__", String(daemonPID)),
                             ("__MCP__", String(mcpPID)), ("__RECEIPT__", receipt)] {
            script = script.replacingOccurrences(of: key, with: value)
        }
        guard script.utf8.count <= 65536 else { throw SNESRuntimeBinding.failure() }
        return .init(script: script + "\n", receipt: Data(receipt.utf8))
    }
}
