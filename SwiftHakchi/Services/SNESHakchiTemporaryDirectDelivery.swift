import Foundation
import SwiftHakchiCore

/// Prepares a single-use RAM transfer only. It does not start the owner or
/// change the game menu; a separate checked handoff is still required. The
/// receipt binds the requested expectations, but does not prove every field
/// was observed on the console or that the staged files remain unchanged.
/// The legacy staged entry still names the upstream wrapper. The direct-entry
/// variant must be selected explicitly; neither variant authorizes launch.
enum SNESHakchiTemporaryDirectDelivery {
    struct Inspection: Sendable {
        let script: String, receipt: Data
        func requireReceipt(_ raw: Data) throws { guard raw == receipt else { throw SNESLibraryInventory.failure() } }
    }
    struct Request: Sendable {
        let plan: SNESHakchiTemporaryDirectLaunch.Plan, script: String, body: Data, receipt: Data
        let nonce: UUID, expected: SNESStartupTrialExpectation, directEntry: Bool
        func stream() throws -> SNESLibraryCopyStream { try .init(script: script, body: body) }
        func requireReceipt(_ value: Data) throws { guard value == receipt else { throw SNESLibraryInventory.failure() } }
        func inspection(received: Data, expected: SNESStartupTrialExpectation, challenge: UUID) throws -> Inspection {
            try requireReceipt(received)
            guard directEntry, self.expected.hwid == expected.hwid, self.expected.runtimeSHA256 == expected.runtimeSHA256,
                  self.expected.wrapperSHA256 == expected.wrapperSHA256, self.expected.deviceVersion == expected.deviceVersion,
                  self.expected.menuWrapperSHA256 == expected.menuWrapperSHA256 else { throw SNESLibraryInventory.failure() }
            let assets = try SNESHakchiTemporaryDirectLauncher.checkedAssets(plan: plan, nonce: nonce)
            let prefix = try SNESLibraryInventoryCommands.prefix(context: expected.runtimeSHA256, hwid: expected.hwid, runtime: expected.runtimeSHA256)
            let result = "SWIFTHAKCHI_SNES_DIRECT_CHECK_V1\nCHALLENGE=\(challenge.uuidString)\nDIRECT_SHA256=\(BackupManifest.digest(receipt))\nEND\n"
            let script = prefix + "(\n" + assets + ") >/dev/null\n" +
                "regular /run/swifthakchi/ready\nvalue=$(\"$B\" sha256sum /run/swifthakchi/ready); test \"${value%% *}\" = '\(BackupManifest.digest(receipt))'\n" +
                "no_game\nprintf '\(result)'\n"
            guard script.utf8.count <= 65536 else { throw SNESLibraryMenu.failure() }
            return .init(script: script, receipt: Data(result.utf8))
        }
    }

    static func prepare(menu: SNESLibraryMenu, code: String, modules: SNESHakchiModuleRelease.Modules,
                        owner: Data, nonce: UUID, stageChallenge: UUID, stageReceipt: Data,
                        expected: SNESStartupTrialExpectation, challenge: UUID, directEntry: Bool = false, displayMode: String? = nil) throws -> Request {
        guard directEntry || displayMode == nil else { throw SNESLibraryMenu.failure() }
        let staged = try SNESHakchiTemporaryGameDelivery.prepare(menu: menu, code: code, nonce: nonce,
            expected: expected, challenge: stageChallenge,
            direct: directEntry ? .init(modules: modules, owner: owner, displayMode: displayMode) : nil)
        try staged.requireReceipt(stageReceipt)
        let plan = try SNESHakchiTemporaryDirectLaunch.prepare(menu: menu, code: code, modules: modules, owner: owner, nonce: nonce, displayMode: displayMode, deviceVersion: expected.deviceVersion)
        guard plan.gameRoot == staged.game.root, plan.gameCode == staged.game.code,
              plan.files["compat/alien3.smc"]?.bytes == staged.game.rom,
              plan.runRoot == "/run/swifthakchi", plan.moduleRoot == SNESHakchiModuleRuntime.root else { throw SNESLibraryMenu.failure() }
        func safe(_ path: String) -> Bool {
            !path.isEmpty && path.utf8.count < 128 && !path.split(separator: "/").contains("..") &&
                path.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 47, 95].contains($0) }
        }
        let records = plan.files.keys.sorted().compactMap { key -> (String, SNESHakchiModuleRuntime.File)? in
            guard let value = plan.files[key] else { return nil }; return (key, value)
        }
        let expectedCount = displayMode == nil ? 5 : displayMode == "crt-filter" ? 7 : 6
        guard records.count == expectedCount, records.allSatisfy({ safe($0.0) && !$0.1.bytes.isEmpty }),
              plan.moduleFiles.keys.allSatisfy(safe), !plan.moduleFiles.isEmpty else { throw SNESLibraryMenu.failure() }
        let total = records.reduce(0) { $0 + $1.1.bytes.count }, largest = records.map { $0.1.bytes.count }.max() ?? 0
        guard total <= 6 * 1024 * 1024, largest <= 4 * 1024 * 1024 + 512 else { throw SNESLibraryMenu.failure() }
        var manifestText = records.map { "FILE " + $0.0 + " " + String($0.1.bytes.count) + " " + $0.1.sha256 + " " + ($0.1.executable ? "0700" : "0600") + "\n" }.joined()
        for name in plan.moduleFiles.keys.sorted() { manifestText += "MODULE " + name + " " + plan.moduleFiles[name]!.sha256 + "\n" }
        for name in plan.configuration.environment.keys.sorted() { manifestText += "ENV " + name + "=" + plan.configuration.environment[name]! + "\n" }
        for (name, data) in [("launch", staged.game.launcher), ("desktop", staged.game.desktop),
                             ("artwork", staged.game.artwork), ("thumbnail", staged.game.thumbnail)] {
            manifestText += "GAME " + name + " " + BackupManifest.digest(data) + "\n"
        }
        manifestText += "SOURCE_CODE " + code + "\n"
        manifestText += "GAME_ROOT " + plan.gameRoot + "\nRUN_ROOT " + plan.runRoot + "\nMODULE_ROOT " + plan.moduleRoot + "\nSTAGE " + BackupManifest.digest(stageReceipt) + "\n"
        let manifest = Data(manifestText.utf8)
        let binding = BackupManifest.digest(Data(("SWIFTHAKCHI_DIRECT_BINDING_V1\nCHALLENGE=\(challenge.uuidString)\nHWID=\(expected.hwid)\nRUNTIME=\(expected.runtimeSHA256)\nWRAPPER=\(expected.wrapperSHA256)\nDEVICE=\(expected.deviceVersion)\nMENU=\(expected.menuWrapperSHA256 ?? "-")\n").utf8))
        var script = try SNESLibraryInventoryCommands.prefix(context: expected.runtimeSHA256, hwid: expected.hwid, runtime: expected.runtimeSHA256)
        script += #"""
        T=/tmp
        M=/mnt
        U=/run
        umask 077
        ulimit -f __LIMIT__
        directory "$T"; directory "$M"; directory "$U"
        game="$T/swifthakchi-hakchi-game-__NONCE__"
        out="$U/swifthakchi"
        module="$R/hakchi-module"
        "$B" awk -v t="$T" -v m="$M" -v u="$U" -v r="$R" -v g="$game" -v o="$out" '
          $2==t {a++;if($3!="tmpfs")bad=1} $2==m {b++;if($3!="tmpfs")bad=1} $2==u {c++;if($3!="tmpfs" || index("," $4 ",",",noexec,"))bad=1}
          $2==g || index($2,g "/")==1 || $2==o || index($2,o "/")==1 || $2==r || index($2,r "/")==1 {bad=1}
          END {exit !(a==1 && b==1 && c==1 && !bad)}' /proc/mounts
        regular "$R/hakchi-module-loader"
        value=$("$B" sha256sum "$R/hakchi-module-loader"); test "${value%% *}" = __LOADER__
        "$B" sh "$R/hakchi-module-loader" --check
        directory "$game"; directory "$game/profile"; directory "$game/profile/input"; directory "$game/profile/output"
        test "$("$B" ls -A "$game/profile")" = "$(printf '%s\n' input output)"
        test -z "$("$B" ls -A "$game/profile/input")"
        test -z "$("$B" ls -A "$game/profile/output")"
        test ! -e "$out" && test ! -L "$out" || exit 1
        no_compat() {
          for program in retroarch-clove retroarch-clover retroarch-clover-child snes9x2010 trial-menu-owne trial-owner; do
            if _hc_pid_output=$("$B" pidof "$program" 2>/dev/null); then
              return 83
            else
              _hc_pid_status=$?; test "$_hc_pid_status" = 1 && test -z "$_hc_pid_output" || return 83
            fi
          done
        }
        no_compat
        checked() {
          file=$1; bytes=$2; hash=$3
          regular "$file"; test "$("$B" stat -c '%s' "$file")" = "$bytes"
          value=$("$B" sha256sum "$file"); test "${value%% *}" = "$hash"
        }
        """# + "\n"
        let entry = "menu/" + staged.game.code + "/" + staged.game.code
        let gameFiles: [(String, Data)] = [("ready", stageReceipt), (staged.romName, staged.game.rom),
            ("launch", staged.game.launcher), (entry + ".desktop", staged.game.desktop),
            (entry + ".png", staged.game.artwork), (entry + "_small.png", staged.game.thumbnail)]
        script += "verify_game() {\n  directory \"$game/menu\"; directory \"$game/menu/\(staged.game.code)\"\n"
        for (name, data) in gameFiles {
            script += "  checked \"$game/\(name)\" \(data.count) '\(BackupManifest.digest(data))'\n"
        }
        script += "  test -x \"$game/launch\"\n}\nverify_game\n"
        var directories = Set<String>()
        for name in plan.moduleFiles.keys {
            var parts = name.split(separator: "/").map(String.init); parts.removeLast()
            for n in 1...parts.count { directories.insert(parts.prefix(n).joined(separator: "/")) }
        }
        for name in directories.sorted() { script += "directory \"$R/\(name)\"\n" }
        func appendModuleChecks(_ output: inout String) {
            for name in plan.moduleFiles.keys.sorted() {
                let file = plan.moduleFiles[name]!
                output += "checked \"$R/\(name)\" \(file.bytes.count) '\(file.sha256)'\n"
            }
        }
        appendModuleChecks(&script)
        script += #"""
        no_game; no_compat
        space=$("$B" stat -f -c '%S %b %a' "$U"); set -- $space
        test "$#" = 3
        test "$1" -gt 0
        test "$3" -ge 0
        test "$(( $1 * $3 ))" -ge __NEEDED__
        "$B" mkdir -m 0700 "$out" "$out/compat"
        directory "$out"; directory "$out/compat"
        exec 3<&0
        write_file() {
          file="$out/$1"; bytes=$2; hash=$3; mode=$4
          test ! -e "$file" && test ! -L "$file" || exit 1
          set -C; exec 7> "$file"; set +C
          written=0; remaining=$bytes
          while test "$remaining" -ge 512; do
            blocks=$((remaining / 512))
            "$B" dd ibs=512 obs=65536 count="$blocks" <&3 >&7 2>/dev/null
            progress=$("$B" stat -L -c '%s' "/proc/$$/fd/7")
            test "$progress" -gt "$written" && test "$progress" -le "$bytes" || exit 1
            written=$progress; remaining=$((bytes - written))
          done
          if test "$remaining" -gt 0; then "$B" dd ibs=1 obs=65536 count="$remaining" <&3 >&7 2>/dev/null; fi
          exec 7>&-
          checked "$file" "$bytes" "$hash"
          "$B" chmod "$mode" "$file"
        }
        """# + "\n"
        for (name, file) in records { script += "write_file '\(name)' \(file.bytes.count) '\(file.sha256)' '\(file.executable ? "0700" : "0600")'\n" }
        script += "IFS= read -r ending <&3; test \"$ending\" = 'END \(challenge.uuidString)'; exec 3<&-\n"
        appendModuleChecks(&script)
        script += "no_game; no_compat\nverify_game\ntest \"$(\"$B\" ls -A \"$game/profile\")\" = \"$(printf '%s\\n' input output)\"\ntest -z \"$(\"$B\" ls -A \"$game/profile/input\")\"\ntest -z \"$(\"$B\" ls -A \"$game/profile/output\")\"\n(set -C; printf '__RECEIPT__' > \"$out/ready\")\nchecked \"$out/ready\" __RECEIPT_BYTES__ '__RECEIPT_SHA__'\nprintf '__RECEIPT__'\n"
        // Keep the library identity distinct from the randomly generated trial
        // code. The manifest already binds both the selected code and staged
        // ROM bytes; exposing them here makes that binding available to later
        // recovery work without treating the disposable code as the game ID.
        let receipt = "SWIFTHAKCHI_SNES_DIRECT_RAM_V2\nCHALLENGE=\(challenge.uuidString)\nNONCE=\(nonce.uuidString)\nCODE=\(plan.gameCode)\nSOURCE_CODE=\(code)\nSOURCE_ROM_SHA256=\(BackupManifest.digest(staged.game.rom))\nBINDING=\(binding)\nFILES_SHA256=\(BackupManifest.digest(manifest))\nEND\n"
        let loaderSHA = try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: expected.deviceVersion)
        for (key, value) in [("__LIMIT__", String((largest + 511) / 512)), ("__NONCE__", nonce.uuidString),
                             ("__LOADER__", loaderSHA), ("__NEEDED__", String(total + 1024 * 1024)),
                             ("__RECEIPT__", receipt), ("__RECEIPT_BYTES__", String(receipt.utf8.count)), ("__RECEIPT_SHA__", BackupManifest.digest(Data(receipt.utf8)))] {
            script = script.replacingOccurrences(of: key, with: value)
        }
        var body = Data(); for (_, file) in records { body.append(file.bytes) }
        body.append(Data(("END " + challenge.uuidString + "\n").utf8))
        guard script.utf8.count <= 65536 else { throw SNESLibraryMenu.failure() }
        return .init(plan: plan, script: script, body: body, receipt: Data(receipt.utf8), nonce: nonce, expected: expected, directEntry: directEntry)
    }
}
