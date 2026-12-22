import Foundation
import SwiftHakchiCore

/// Stages a reviewed trial entry in tmpfs only. It does not change the active
/// menu, create a persistent profile, start a game, or authorize USB access.
enum SNESHakchiTemporaryGameDelivery {
    struct DirectInputs: Sendable {
        let modules: SNESHakchiModuleRelease.Modules, owner: Data, displayMode: String?
        init(modules: SNESHakchiModuleRelease.Modules, owner: Data, displayMode: String? = nil) {
            self.modules = modules; self.owner = owner; self.displayMode = displayMode
        }
    }
    struct Staged: Sendable { let game: SNESHakchiTemporaryGame, challenge: UUID, receipt: Data }
    struct Request: Sendable {
        let game: SNESHakchiTemporaryGame, romName: String, script: String, body: Data, receipt: Data, challenge: UUID
        func stream() throws -> SNESLibraryCopyStream { try .init(script: script, body: body) }
        func requireReceipt(_ raw: Data) throws { guard raw == receipt else { throw SNESLibraryInventory.failure() } }
        func staged(from raw: Data) throws -> Staged { try requireReceipt(raw); return .init(game: game, challenge: challenge, receipt: raw) }
    }
    static func prepare(menu: SNESLibraryMenu, code: String, nonce: UUID,
                        expected: SNESStartupTrialExpectation, challenge: UUID, direct: DirectInputs? = nil) throws -> Request {
        try expected.validate()
        guard [UInt16(0x6a0c), UInt16(0x6a0d)].contains(expected.deviceVersion) else { throw SNESLibraryMenu.failure() }
        let loaderSHA = try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: expected.deviceVersion)
        let game: SNESHakchiTemporaryGame
        if let direct {
            game = try SNESHakchiTemporaryGame.prepareDirect(menu: menu, code: code, nonce: nonce, modules: direct.modules, owner: direct.owner, displayMode: direct.displayMode, deviceVersion: expected.deviceVersion)
        } else {
            game = try SNESHakchiTemporaryGame.prepare(menu: menu, code: code, nonce: nonce)
        }
        guard let placement = menu.description.placements.first(where: { $0.code == code && $0.kind == "compat" }),
              let object = placement.rom, let ext = object.split(separator: ".").last,
              ["sfc", "smc"].contains(String(ext)) else { throw SNESLibraryMenu.failure() }
        let romName = "game." + String(ext)
        let returnScript = try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: expected.runtimeSHA256)
        let mountScript = try SNESHakchiTemporaryMount.script(nonce: nonce, runtimeSHA256: expected.runtimeSHA256)
        let restartScript = try SNESHakchiTemporaryMenuRestart.script(nonce: nonce, runtimeSHA256: expected.runtimeSHA256)
        let records: [(String, Data, String)] = [
            ("launch", game.launcher, "0700"),
            ("return", Data(returnScript.utf8), "0700"),
            ("mount", Data(mountScript.utf8), "0700"),
            ("restart", Data(restartScript.utf8), "0700"),
            ("menu/" + game.code + "/" + game.code + ".desktop", game.desktop, "0600"),
            ("menu/" + game.code + "/" + game.code + ".png", game.artwork, "0600"),
            ("menu/" + game.code + "/" + game.code + "_small.png", game.thumbnail, "0600"),
            (romName, game.rom, "0600")
        ]
        let largest = records.map { $0.1.count }.max() ?? 0, total = records.reduce(0) { $0 + $1.1.count }
        guard records.allSatisfy({ !$0.1.isEmpty }), largest <= 4 * 1024 * 1024 + 512, total <= 6 * 1024 * 1024 else { throw SNESLibraryMenu.failure() }
        var script = try SNESLibraryInventoryCommands.prefix(context: expected.runtimeSHA256, hwid: expected.hwid, runtime: expected.runtimeSHA256)
        script += #"""
        T=/tmp
        umask 077
        ulimit -f __LIMIT__
        directory "$T"
        "$B" awk -v t="$T" '$2==t {a++;if($3!="tmpfs")bad=1} END {exit !(a==1 && !bad)}' /proc/mounts
        regular "$R/hakchi-module-loader"
        value=$("$B" sha256sum "$R/hakchi-module-loader"); test "${value%% *}" = __LOADER__
        "$B" sh "$R/hakchi-module-loader" --check
        for d in /var/lib/clover /var/lib/clover/profiles /var/lib/clover/profiles/0; do data_directory "$d"; done
        profile=/var/lib/clover/profiles/0/__CODE__
        test ! -e "$profile" && test ! -L "$profile" || exit 1
        root="$T/swifthakchi-hakchi-game-__NONCE__"
        test ! -e "$root" && test ! -L "$root" || exit 1
        space=$("$B" stat -f -c '%S %b %a' "$T"); set -- $space
        test "$#" = 3; test "$1" -gt 0 && test "$3" -ge 0 || exit 1
        test "$(( $1 * $3 ))" -ge __NEEDED__
        "$B" mkdir -m 0700 "$root" "$root/menu" "$root/menu/__CODE__" "$root/profiles" "$root/profiles/__CODE__" "$root/profile" "$root/profile/input" "$root/profile/output"
        for d in "$root" "$root/menu" "$root/menu/__CODE__" "$root/profiles" "$root/profiles/__CODE__" "$root/profile" "$root/profile/input" "$root/profile/output"; do directory "$d"; done
        exec 3<&0
        write_file() {
          file="$root/$1"; bytes=$2; hash=$3; mode=$4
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
          regular "$file"; test "$("$B" stat -c '%s' "$file")" = "$bytes"
          value=$("$B" sha256sum "$file"); test "${value%% *}" = "$hash"
          "$B" chmod "$mode" "$file"
        }
        """# + "\n"
        for (path, bytes, mode) in records {
            script += "write_file '" + path + "' " + String(bytes.count) + " '" + BackupManifest.digest(bytes) + "' '" + mode + "'\n"
        }
        script += #"""
        IFS= read -r ending <&3; test "$ending" = 'END __CHALLENGE__'; exec 3<&-
        no_game
        for d in /var/lib/clover /var/lib/clover/profiles /var/lib/clover/profiles/0; do data_directory "$d"; done
        test ! -e "$profile" && test ! -L "$profile" || exit 1
        test ! -e "$root/ready" && test ! -L "$root/ready" || exit 1
        (set -C; printf '__RECEIPT__' > "$root/ready")
        regular "$root/ready"
        value=$("$B" sha256sum "$root/ready"); test "${value%% *}" = '__RECEIPT_SHA__'
        no_game
        printf '__RECEIPT__'
        """#
        let directBinding = direct == nil ? "" : "LAUNCH_SHA256=\(BackupManifest.digest(game.launcher))\n"
        let version = direct == nil ? "V1" : "V2"
        let receipt = "SWIFTHAKCHI_SNES_TEMPORARY_GAME_\(version)\nCHALLENGE=\(challenge.uuidString)\nNONCE=\(nonce.uuidString)\nCODE=\(game.code)\nROM_SHA256=\(BackupManifest.digest(game.rom))\n\(directBinding)END\n"
        for (key, value) in [("__LIMIT__", String((largest + 511) / 512)), ("__LOADER__", loaderSHA),
            ("__CODE__", game.code), ("__NONCE__", nonce.uuidString), ("__NEEDED__", String(total + 1024 * 1024)),
            ("__CHALLENGE__", challenge.uuidString), ("__RECEIPT__", receipt), ("__RECEIPT_SHA__", BackupManifest.digest(Data(receipt.utf8)))] {
            script = script.replacingOccurrences(of: key, with: value)
        }
        var body = Data(); for (_, bytes, _) in records { body.append(bytes) }
        body.append(Data(("END " + challenge.uuidString + "\n").utf8))
        guard script.utf8.count <= 65536 else { throw SNESLibraryMenu.failure() }
        return .init(game: game, romName: String(romName), script: script + "\n", body: body, receipt: Data(receipt.utf8), challenge: challenge)
    }
}
