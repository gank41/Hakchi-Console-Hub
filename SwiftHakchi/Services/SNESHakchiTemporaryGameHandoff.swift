import Foundation
import SwiftHakchiCore

/// Read-only check of the exact staged game and trial player. A separate
/// operation must still establish profile isolation and switch the menu.
enum SNESHakchiTemporaryGameHandoff {
    struct DirectProof: Sendable {
        let modules: SNESHakchiModuleRelease.Modules, owner: Data, challenge: UUID, receipt: Data
        let displayMode: String?
        init(modules: SNESHakchiModuleRelease.Modules, owner: Data, challenge: UUID, receipt: Data, displayMode: String? = nil) {
            self.modules = modules; self.owner = owner; self.challenge = challenge; self.receipt = receipt; self.displayMode = displayMode
        }
    }
    struct Inspection: Sendable {
        let script: String, receipt: Data
        func requireReceipt(_ raw: Data) throws { guard raw == receipt else { throw SNESLibraryInventory.failure() } }
    }
    static func prepare(menu: SNESLibraryMenu, code: String, nonce: UUID, stageChallenge: UUID, stageReceipt: Data,
                        expected: SNESStartupTrialExpectation, challenge: UUID, direct: DirectProof? = nil) throws -> Inspection {
        let stage = try SNESHakchiTemporaryGameDelivery.prepare(menu: menu, code: code, nonce: nonce, expected: expected,
            challenge: stageChallenge, direct: direct.map { .init(modules: $0.modules, owner: $0.owner, displayMode: $0.displayMode) })
        try stage.requireReceipt(stageReceipt)
        var directInspection: SNESHakchiTemporaryDirectDelivery.Inspection?
        if let direct {
            let transfer = try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: code, modules: direct.modules,
                owner: direct.owner, nonce: nonce, stageChallenge: stageChallenge, stageReceipt: stageReceipt,
                expected: expected, challenge: direct.challenge, directEntry: true, displayMode: direct.displayMode)
            directInspection = try transfer.inspection(received: direct.receipt, expected: expected, challenge: UUID())
        }
        let game = stage.game
        let returnScript = try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: expected.runtimeSHA256)
        let mountScript = try SNESHakchiTemporaryMount.script(nonce: nonce, runtimeSHA256: expected.runtimeSHA256)
        let restartScript = try SNESHakchiTemporaryMenuRestart.script(nonce: nonce, runtimeSHA256: expected.runtimeSHA256)
        let records: [(String, Data)] = [
            ("launch", game.launcher), ("return", Data(returnScript.utf8)), ("mount", Data(mountScript.utf8)), ("restart", Data(restartScript.utf8)), ("menu/" + game.code + "/" + game.code + ".desktop", game.desktop),
            ("menu/" + game.code + "/" + game.code + ".png", game.artwork),
            ("menu/" + game.code + "/" + game.code + "_small.png", game.thumbnail),
            (stage.romName, game.rom), ("ready", stageReceipt)
        ]
        var script = try SNESLibraryInventoryCommands.prefix(context: expected.runtimeSHA256, hwid: expected.hwid, runtime: expected.runtimeSHA256)
        script += #"""
        T=/tmp
        directory "$T"
        "$B" awk -v t="$T" '$2==t {a++;if($3!="tmpfs")bad=1} END {exit !(a==1 && !bad)}' /proc/mounts
        regular "$R/hakchi-module-loader"
        value=$("$B" sha256sum "$R/hakchi-module-loader"); test "${value%% *}" = __LOADER__
        "$B" sh "$R/hakchi-module-loader" --check
        for d in /var/lib/clover /var/lib/clover/profiles /var/lib/clover/profiles/0; do data_directory "$d"; done
        profile=/var/lib/clover/profiles/0/__CODE__
        test ! -e "$profile" && test ! -L "$profile" || exit 1
        "$B" awk '$2=="/var/lib/clover/profiles/0" {n++} END {exit n!=0}' /proc/mounts
        root="$T/swifthakchi-hakchi-game-__NONCE__"
        for d in "$root" "$root/menu" "$root/menu/__CODE__" "$root/profiles" "$root/profiles/__CODE__" "$root/profile" "$root/profile/input" "$root/profile/output"; do directory "$d"; done
        test "$("$B" ls -A "$root")" = "$(printf '%s\n' '__ROM__' launch menu mount profile profiles ready restart return)"
        test "$("$B" ls -A "$root/menu")" = '__CODE__'
        test "$("$B" ls -A "$root/menu/__CODE__")" = "$(printf '%s\n' '__CODE__.desktop' '__CODE__.png' '__CODE___small.png')"
        test "$("$B" ls -A "$root/profiles")" = '__CODE__'
        test "$("$B" ls -A "$root/profile")" = "$(printf '%s\n' input output)"
        test -z "$("$B" ls -A "$root/profiles/__CODE__")"
        test -z "$("$B" ls -A "$root/profile/input")"
        test -z "$("$B" ls -A "$root/profile/output")"
        checked() {
          file="$root/$1"; bytes=$2; hash=$3
          regular "$file"; test "$("$B" stat -c '%s' "$file")" = "$bytes"
          value=$("$B" sha256sum "$file"); test "${value%% *}" = "$hash"
        }
        """# + "\n"
        for (path, bytes) in records {
            script += "checked '" + path + "' " + String(bytes.count) + " '" + BackupManifest.digest(bytes) + "'\n"
        }
        script += #"""
        test -x "$root/launch" && test -x "$root/return" && test -x "$root/mount" && test -x "$root/restart" || exit 1
        no_game
        test ! -e "$profile" && test ! -L "$profile" || exit 1
        printf '__RECEIPT__'
        """#
        let directBinding = direct.map { "DIRECT_SHA256=\(BackupManifest.digest($0.receipt))\n" } ?? ""
        let receipt = "SWIFTHAKCHI_SNES_TEMPORARY_GAME_CHECK_V1\nCHALLENGE=\(challenge.uuidString)\nNONCE=\(nonce.uuidString)\nCODE=\(game.code)\nSTAGE_SHA256=\(BackupManifest.digest(stageReceipt))\n\(directBinding)END\n"
        let loaderSHA = try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: expected.deviceVersion)
        for (key, value) in [("__LOADER__", loaderSHA), ("__CODE__", game.code), ("__ROM__", stage.romName),
                             ("__NONCE__", nonce.uuidString), ("__RECEIPT__", receipt)] {
            script = script.replacingOccurrences(of: key, with: value)
        }
        // Do not put this subshell on the left of ||: POSIX shells suppress
        // errexit inside such a subshell, allowing failed checks to continue.
        if let directInspection { script = "set -eu\n(\n" + directInspection.script + ") >/dev/null\n" + script }
        guard script.utf8.count <= 65536 else { throw SNESLibraryMenu.failure() }
        return .init(script: script + "\n", receipt: Data(receipt.utf8))
    }
}
