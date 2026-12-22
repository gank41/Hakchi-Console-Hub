import Foundation
import SwiftHakchiCore

/// Reports a temporary-session observation, not a persistent-save receipt.
enum SNESTemporarySRAMObservation {
    static let helperSHA256 = "8882bbe7e26567e5a2dfe85c870ed10130467f828aafea7f2192569a92e28f34"
    static let legacyHelperSHA256 = "438784f676e76049c1e1de414456613978d3595459bd64ec45d5f032c27589b3"

    static func bundledHelper() throws -> Data {
        guard let url = Bundle.appBundle.url(forResource: "sram-observer", withExtension: nil,
                                              subdirectory: "SNESCompatibilityDirectOwner") else { throw SNESLibraryInventory.failure() }
        let data = try RecoveryMaterialReader.readFile(at: url, maximumBytes: 262144)
        guard BackupManifest.digest(data) == helperSHA256 else { throw SNESLibraryInventory.failure() }
        return data
    }

    static func readerOption(helperDigest: String, ownerDigest: String) throws -> String {
        switch ownerDigest {
        case SNESRAMMenuSignalTrialBuilder.ownerSHA256 where helperDigest == helperSHA256 || helperDigest == legacyHelperSHA256:
            return ""
        case let digest where helperDigest == helperSHA256 && SNESHakchiTemporaryDirectLaunch.isDescriptorOwner(digest):
            return " --descriptor-save"
        default:
            throw SNESLibraryInventory.failure()
        }
    }

    struct Value: Equatable { let size: Int; let sha256: String? }
    struct Request: Sendable {
        let script: String, body: Data, nonce: UUID, challenge: UUID
        func stream() throws -> SNESLibraryCopyStream { try .init(script: script, body: body) }
        func parse(_ data: Data) throws -> Value { try SNESTemporarySRAMObservation.parse(data, nonce: nonce, challenge: challenge) }
    }
    /// Copies one pinned diagnostic into RAM and reports only the temporary
    /// profile. It does not copy, publish, or recover a saved game. The caller
    /// must bind the connection to the same live temporary boot.
    static func prepare(direct: SNESHakchiTemporaryDirectDelivery.Request, directReceipt: Data,
                        helper: Data, daemonPID: Int, challenge: UUID) throws -> Request {
        try direct.requireReceipt(directReceipt)
        guard direct.directEntry, (2...4194304).contains(daemonPID), !helper.isEmpty, helper.count <= 262144,
              let owner = direct.plan.files["compat/trial-menu-owner"] else { throw SNESLibraryInventory.failure() }
        let digest = BackupManifest.digest(helper)
        let readerOption = try readerOption(helperDigest: digest, ownerDigest: owner.sha256)
        let elf = try ARMRuntimeELF(data: helper)
        guard elf.type == 2, elf.interpreter == nil, elf.dependencies.isEmpty else { throw SNESLibraryInventory.failure() }
        let assets = try SNESHakchiTemporaryDirectLauncher.checkedAssets(plan: direct.plan, nonce: direct.nonce)
        let prefix = try SNESLibraryInventoryCommands.prefix(context: direct.expected.runtimeSHA256,
            hwid: direct.expected.hwid, runtime: direct.expected.runtimeSHA256)
        let returnHash = BackupManifest.digest(Data(try SNESHakchiTemporaryReturn.script(nonce: direct.nonce, runtimeSHA256: direct.expected.runtimeSHA256).utf8))
        let script = prefix + "(\n" + assets + ") >/dev/null\n" + #"""
        O=/run/swifthakchi
        game="/tmp/swifthakchi-hakchi-game-__NONCE__"
        profile=/var/lib/clover/profiles/0
        init=/etc/init.d/S81clover-mcp
        config=/usr/share/applications/clover-mcp.desktop
        post_switch() {
          directory "$game/profiles"; directory "$profile"
          regular "$R/temporary-game-return"; regular "$init"
          value=$("$B" sha256sum "$R/temporary-game-return"); test "${value%% *}" = __RETURN_HASH__
          test "$("$B" stat -c '%d:%i' "$profile")" = "$("$B" stat -c '%d:%i' "$game/profiles")"
          test "$("$B" stat -c '%d:%i' "$init")" = "$("$B" stat -c '%d:%i' "$R/temporary-game-return")"
          "$B" awk -v p="$profile" -v i="$init" -v c="$config" '
            $2==p {a++;if($3!="tmpfs")bad=1}
            $2==i {b++;if($3!="tmpfs")bad=1}
            $2==c {d++;if($3!="tmpfs")bad=1}
            END {exit !(a==1 && b==2 && d==1 && !bad)}' /proc/mounts
          regular "$R/mcp-template"; regular "$R/mcp-selected"; regular "$config"
          value=$("$B" sha256sum "$R/mcp-template"); test "${value%% *}" = __TEMPLATE_HASH__
          test "$("$B" stat -c '%d:%i' "$config")" = "$("$B" stat -c '%d:%i' "$R/mcp-selected")"
          value=$("$B" awk -v folder="$game/menu" '$0=="GamesFolder = /usr/share/games" {print "GamesFolder = " folder;n++;next}{print}END{if(n!=1)exit 1}' "$R/mcp-template" | "$B" sha256sum)
          selected=$("$B" sha256sum "$config"); test "${value%% *}" = "${selected%% *}"
          regular "$R/daemon.pid"; daemon=$("$B" cat "$R/daemon.pid"); test "$daemon" = __DAEMON__
          test "$("$B" readlink -f "/proc/$daemon/exe")" = "$R/ld-linux-armhf.so.3"
          mcp=$("$B" pidof clover-mcp); case "$mcp" in ''|*[!0-9]*) return 1;; esac
          test "$mcp" -gt 1 && test "$mcp" != "$daemon"
          test "$("$B" readlink -f "/proc/$mcp/exe")" = /usr/bin/clover-mcp
          regular "$O/trial-owner-lifecycle"
          test "$("$B" stat -c '%s' "$O/trial-owner-lifecycle")" -le 4096
          lifecycle=$("$B" cat "$O/trial-owner-lifecycle")
          test "$lifecycle" = "$(printf '%s\n' OWNER_START POWER_READY WAIT_BEGIN WAIT_DONE GAME_STARTED SIGNAL_RECEIVED TRANSITION_BEGIN GAME_REAPED TRANSITION_FINISH OWNER_RETURN)"
        }
        no_compat() {
          for program in retroarch retroarch-clove retroarch-clover retroarch-clover-child trial-menu-owne trial-owner; do
            if pids=$("$B" pidof "$program" 2>/dev/null); then
              return 83
            else
              status=$?; test "$status" = 1 && test -z "$pids" || return 83
            fi
          done
        }
        no_compat; post_switch
        first_mcp=$mcp; first_daemon=$daemon
        target="/run/swifthakchi/sram-observer-__CHALLENGE__"
        test ! -e "$target" && test ! -L "$target"
        umask 077
        set -C; exec 7> "$target"; set +C
        exec 3<&0
        written=0; remaining=__BYTES__
        while test "$remaining" -ge 512; do
          blocks=$((remaining / 512))
          "$B" dd ibs=512 obs=65536 count="$blocks" <&3 >&7 2>/dev/null
          progress=$("$B" stat -L -c '%s' "/proc/$$/fd/7")
          test "$progress" -gt "$written" && test "$progress" -le __BYTES__
          written=$progress; remaining=$((__BYTES__ - written))
        done
        if test "$remaining" -gt 0; then "$B" dd ibs=1 obs=65536 count="$remaining" <&3 >&7 2>/dev/null; fi
        exec 7>&-
        IFS= read -r ending <&3; test "$ending" = 'END __CHALLENGE__'; exec 3<&-
        regular "$target"; test "$("$B" stat -c '%s' "$target")" = __BYTES__
        value=$("$B" sha256sum "$target"); test "${value%% *}" = __HASH__
        "$B" chmod 700 "$target"
        no_game; no_compat; post_switch
        test "$mcp" = "$first_mcp" && test "$daemon" = "$first_daemon"
        output=$("$target" __NONCE__ __CHALLENGE____READER_OPTION__)
        no_game; no_compat; post_switch
        test "$mcp" = "$first_mcp" && test "$daemon" = "$first_daemon"
        printf '%s\n' "$output"
        """# + "\n"
        var final = script
        for (key, value) in [("__CHALLENGE__", challenge.uuidString), ("__NONCE__", direct.nonce.uuidString),
                             ("__BYTES__", String(helper.count)), ("__HASH__", digest), ("__READER_OPTION__", readerOption),
                             ("__RETURN_HASH__", returnHash), ("__DAEMON__", String(daemonPID)),
                             ("__TEMPLATE_HASH__", SNESMenuAdapterScripts.mcpDesktopSHA256)] {
            final = final.replacingOccurrences(of: key, with: value)
        }
        guard final.utf8.count <= 65536 else { throw SNESLibraryInventory.failure() }
        return .init(script: final, body: helper + Data(("END " + challenge.uuidString + "\n").utf8), nonce: direct.nonce, challenge: challenge)
    }
    static func parse(_ data: Data, nonce: UUID, challenge: UUID) throws -> Value {
        guard data.count <= 512, let text = String(data: data, encoding: .ascii) else { throw SNESLibraryInventory.failure() }
        let lines = text.components(separatedBy: "\n")
        guard lines.count == 8, lines[0] == "SWIFTHAKCHI_TRIAL_SRAM_OBSERVATION_V1",
              lines[1] == "NONCE=" + nonce.uuidString, lines[2] == "CHALLENGE=" + challenge.uuidString,
              lines[3].hasPrefix("PRESENT="), lines[4].hasPrefix("SIZE="), lines[5].hasPrefix("SHA256="),
              lines[6] == "END", lines[7].isEmpty else { throw SNESLibraryInventory.failure() }
        let present = String(lines[3].dropFirst(8)), sizeText = String(lines[4].dropFirst(5)),
            digest = String(lines[5].dropFirst(7))
        guard let size = Int(sizeText), String(size) == sizeText else { throw SNESLibraryInventory.failure() }
        if present == "0", size == 0, digest == "-" { return .init(size: 0, sha256: nil) }
        guard present == "1", (1...131072).contains(size), digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw SNESLibraryInventory.failure() }
        return .init(size: size, sha256: digest)
    }
}
