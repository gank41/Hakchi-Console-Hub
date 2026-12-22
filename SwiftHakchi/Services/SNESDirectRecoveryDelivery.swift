import Foundation
import SwiftHakchiCore

/// Prepares a bounded transfer into temporary console memory. Preparing this
/// request does not contact a console, change its game menu or restore saves.
enum SNESDirectRecoveryDelivery {
    struct Request: Sendable {
        let script: String, body: Data, receipt: Data
        func stream() throws -> SNESLibraryCopyStream { try .init(script: script, body: body) }
        func requireReceipt(_ data: Data) throws { guard data == receipt else { throw SNESLibraryInventory.failure() } }
    }

    static func prepare(helper: Data, hwid: String, contextSHA256: String, runtimeSHA256: String,
                        selection: SNESLibraryInventory.Selection, challenge: UUID) throws -> Request {
        try SNESDirectRecoveryHelper.validate(helper)
        guard SNESDataSnapshotChunk.isDigest(selection.selectorSHA256),
              BackupManifest.digest(try selection.bytes()) == selection.selectorSHA256 else { throw SNESLibraryInventory.failure() }
        var script = try SNESLibraryInventoryCommands.prefix(context: contextSHA256, hwid: hwid, runtime: runtimeSHA256)
        script += "current_selection() {\n" + SNESReplacementSaveStageCommands.selectionCheck(selection) + "}\nM=/mnt\n"
        script += "# SNES_DIRECT_RECOVERY_DELIVERY_BODY\n"
        script += #"""
        umask 077
        ulimit -f __LIMIT__
        directory "$M"; directory "$R"
        test "$("$B" stat -c '%d' "$R")" = "$("$B" stat -c '%d' "$M")"
        exec 8<"$R"
        D="/proc/$$/fd/8"
        H="$D/__HELPER_NAME__"
        stage="$D/.direct-recovery-__NONCE__"
        check_runtime() {
          directory "$R"
          test "$("$B" stat -c '%d %i' "$R")" = "$("$B" stat -L -c '%d %i' "$D")"
          "$B" awk -v r="$R" -v s="$R/.direct-recovery-__NONCE__" '$2=="/mnt" {n++;if($3!="tmpfs"||!index("," $4 ",",",rw,")||index("," $4 ",",",noexec,"))bad=1} $2==r || $2==r "/__HELPER_NAME__" || $2==s {bad=1} END {exit !(n==1&&!bad)}' /proc/mounts
        }
        check_runtime; current_selection; no_game
        helper_check() {
          test -f "$H" && test ! -L "$H"; test "$("$B" stat -c '%u' "$H")" = 0
          links=$("$B" stat -c '%h' "$H"); test "$links" = 1 || test "$links" = 2
          test "$("$B" stat -c '%s' "$H")" = __BYTES__
          test "$("$B" stat -c '%d' "$H")" = "$("$B" stat -c '%d' "$M")"
          test "$("$B" stat -c '%a' "$H")" = 700
          value=$("$B" sha256sum "$H"); test "${value%% *}" = '__HASH__'
        }
        result() { printf '%s\n' 'SWIFTHAKCHI_SNES_DIRECT_RECOVERY_READY_V1' 'CHALLENGE __NONCE__' 'CONTEXT __CONTEXT__' 'HWID __HWID__' 'HELPER __HASH__' 'END'; }
        exec 3<&0
        if test -e "$H" || test -L "$H"; then
          helper_check
          value=$("$B" dd bs=1 count=__BYTES__ <&3 2>/dev/null | "$B" sha256sum); test "${value%% *}" = '__HASH__'
          IFS= read -r ending <&3; test "$ending" = 'END __NONCE__'
          exec 3<&-
          helper_check; check_runtime; current_selection; no_game; result; exit 0
        fi
        test ! -e "$stage" && test ! -L "$stage"
        set -C; exec 7> "$stage"; set +C
        held="/proc/$$/fd/7"
        held_token=$("$B" stat -L -c '%d %i' "$held")
        regular "$stage"; test "$("$B" stat -c '%d %i' "$stage")" = "$held_token"
        written=0; remaining=__BYTES__
        while test "$remaining" -ge 512; do
          blocks=$((remaining / 512))
          "$B" dd ibs=512 obs=65536 count="$blocks" <&3 >&7 2>/dev/null
          progress=$("$B" stat -L -c '%s' "$held")
          test "$progress" -gt "$written" && test "$progress" -le __BYTES__
          written=$progress; remaining=$((__BYTES__ - written))
        done
        if test "$remaining" -gt 0; then "$B" dd ibs=1 obs=65536 count="$remaining" <&3 >&7 2>/dev/null; fi
        IFS= read -r ending <&3; test "$ending" = 'END __NONCE__'
        exec 3<&-
        regular "$stage"; test "$("$B" stat -c '%d %i' "$stage")" = "$held_token"
        test "$("$B" stat -L -c '%s' "$held")" = __BYTES__
        value=$("$B" sha256sum "$held"); test "${value%% *}" = '__HASH__'
        check_runtime; current_selection; no_game; "$B" chmod 700 "$held"
        regular "$stage"; test "$("$B" stat -c '%d %i' "$stage")" = "$held_token"
        test ! -e "$H" && test ! -L "$H"
        # Hard-link creation is exclusive on the filesystem; unlike mv -n it
        # cannot replace a destination created after the preceding check.
        "$B" ln -T "$stage" "$H"
        test "$("$B" stat -c '%d %i' "$H")" = "$held_token"
        test "$("$B" stat -c '%d %i' "$stage")" = "$held_token"
        # Keep the extra name in tmpfs until reboot. Conditional unlink by
        # pathname could otherwise remove a different file after a race.
        helper_check; test "$("$B" stat -c '%d %i' "$H")" = "$held_token"
        exec 7>&-; check_runtime; current_selection; no_game; result
        """# + "\n"
        for (key, value) in [("__LIMIT__", String((helper.count + 511) / 512)), ("__BYTES__", String(helper.count)),
                             ("__HELPER_NAME__", SNESDirectRecoveryHelper.consoleFilename), ("__HASH__", SNESDirectRecoveryHelper.sha256), ("__NONCE__", challenge.uuidString),
                             ("__CONTEXT__", contextSHA256), ("__HWID__", hwid)] {
            script = script.replacingOccurrences(of: key, with: value)
        }
        let receipt = Data("SWIFTHAKCHI_SNES_DIRECT_RECOVERY_READY_V1\nCHALLENGE \(challenge.uuidString)\nCONTEXT \(contextSHA256)\nHWID \(hwid)\nHELPER \(SNESDirectRecoveryHelper.sha256)\nEND\n".utf8)
        guard script.utf8.count <= 65536 else { throw SNESLibraryInventory.failure() }
        return .init(script: script, body: helper + Data(("END " + challenge.uuidString + "\n").utf8), receipt: receipt)
    }
}
