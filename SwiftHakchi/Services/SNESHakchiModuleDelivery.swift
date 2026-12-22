import Foundation
import SwiftHakchiCore

/// A guarded, inactive copy of the pinned optional module. The copy does not
/// change the active menu, startup firmware, game files, or saved progress.
enum SNESHakchiModuleDelivery {
    static var loaderSHA256: String { BackupManifest.digest(Data(SNESHakchiModuleRuntime.loader.utf8)) }
    struct Request: Sendable {
        let script: String, body: Data, challenge: UUID, contextSHA256: String, hwid: String, archiveSHA256: String
        func stream() throws -> SNESLibraryCopyStream { try .init(script: script, body: body) }
        var receipt: Data {
            Data(("SWIFTHAKCHI_SNES_HAKCHI_MODULE_V1\nCHALLENGE=\(challenge.uuidString)\nCONTEXT=\(contextSHA256)\nHWID=\(hwid)\nSHA256=\(archiveSHA256)\nEND\n").utf8)
        }
    }
    struct Receipt: Sendable {
        let sha256: String
        init(_ data: Data, request: Request) throws {
            guard data == request.receipt else { throw SNESLibraryInventory.failure() }
            sha256 = request.archiveSHA256
        }
    }
    static func prepare(archive: Data, before: SNESLibraryInventory, runtimeSHA256: String, challenge: UUID, deviceVersion: UInt16 = 0x6a0c) throws -> Request {
        let hash: String, manifestSHA: String
        switch deviceVersion {
        case 0x6a0c: hash = SNESHakchiModuleRuntime.archiveSHA256; manifestSHA = SNESHakchiModuleRuntime.manifestSHA256
        case 0x6a0f: hash = SNESHakchiModuleRuntime.directArchiveSHA256; manifestSHA = SNESHakchiModuleRuntime.recoveryManifestSHA256
        case 0x6a0e: hash = SNESHakchiModuleRuntime.directArchiveSHA256; manifestSHA = SNESHakchiModuleRuntime.directManifestSHA256
        case 0x6a0d: hash = SNESHakchiModuleRuntime.savePublicationCandidateSHA256; manifestSHA = SNESHakchiModuleRuntime.savePublicationCandidateManifestSHA256
        default: throw SNESLibraryMenu.failure()
        }
        let expectedLoaderSHA = try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: deviceVersion)
        guard archive.count == SNESHakchiModuleRuntime.packageBytes(deviceVersion: deviceVersion),
              BackupManifest.digest(archive) == hash,
              before.excludedMenuID == nil, !before.incompleteNamespace else { throw SNESLibraryMenu.failure() }
        let nonce = challenge.uuidString
        let prefix = try SNESLibraryInventoryCommands.prefix(context: before.contextSHA256, hwid: before.hwid, runtime: runtimeSHA256)
        var script = prefix + #"""
        umask 077
        ulimit -f __FILE_LIMIT__
        regular "$R/hakchi-module-loader"
        value=$("$B" sha256sum "$R/hakchi-module-loader"); test "${value%% *}" = __LOADER_SHA__
        regular "$R/hakchi-module-files.sha256"
        value=$("$B" sha256sum "$R/hakchi-module-files.sha256"); test "${value%% *}" = __MANIFEST_SHA__
        make_directory() {
          if test -e "$1" || test -L "$1"; then data_directory "$1"; else "$B" mkdir -m 0700 "$1"; data_directory "$1"; fi
        }
        for d in /var/lib/swifthakchi /var/lib/swifthakchi/snes-compat /var/lib/swifthakchi/snes-compat/hmod; do make_directory "$d"; done
        dir=/var/lib/swifthakchi/snes-compat/hmod
        dir_token=$("$B" stat -c '%d %i %a' "$dir")
        target="$dir/__HASH__.tar"
        stage="$dir/.upload-__NONCE__"
        test ! -e "$stage" && test ! -L "$stage"
        space=$("$B" stat -f -c '%S %b %a' /var/lib); set -- $space
        test "$#" = 3; test "$1" = __BLOCK__; test "$3" -ge 0; test "$3" -le 1048576
        test "$(( $1 * $3 ))" -ge __NEEDED__
        set -C; exec 7> "$stage"; set +C
        stage_token=$("$B" stat -c '%d %i %a' "$stage")
        exec 3<&0
        written=0; remaining=__BYTES__
        while test "$remaining" -ge 512; do
          blocks=$((remaining / 512))
          "$B" dd ibs=512 obs=65536 count="$blocks" conv=fsync <&3 >&7 2>/dev/null
          progress=$("$B" stat -L -c '%s' "/proc/$$/fd/7")
          test "$progress" -gt "$written"; test "$progress" -le __BYTES__
          written=$progress; remaining=$((__BYTES__ - written))
        done
        if test "$remaining" -gt 0; then "$B" dd ibs=1 obs=65536 count="$remaining" conv=fsync <&3 >&7 2>/dev/null; fi
        exec 7>&-
        IFS= read -r ending <&3; test "$ending" = 'END __NONCE__'; exec 3<&-
        data_directory "$dir"; test "$("$B" stat -c '%d %i %a' "$dir")" = "$dir_token"
        regular "$stage"; test "$("$B" stat -c '%d %i %a' "$stage")" = "$stage_token"
        test "$("$B" stat -c '%s' "$stage")" = __BYTES__
        value=$("$B" sha256sum "$stage"); test "${value%% *}" = __HASH__
        no_game
        if test -e "$target" || test -L "$target"; then
          regular "$target"; test "$("$B" stat -c '%s' "$target")" = __BYTES__
          value=$("$B" sha256sum "$target"); test "${value%% *}" = __HASH__
          regular "$stage"; test "$("$B" stat -c '%d %i %a' "$stage")" = "$stage_token"
          "$B" rm "$stage"
        else
          "$B" mv -n "$stage" "$target"
          test ! -e "$stage" && test ! -L "$stage"
        fi
        data_directory "$dir"; test "$("$B" stat -c '%d %i %a' "$dir")" = "$dir_token"
        regular "$target"; test "$("$B" stat -c '%s' "$target")" = __BYTES__
        value=$("$B" sha256sum "$target"); test "${value%% *}" = __HASH__
        "$B" sync; no_game
        "$B" sh "$R/hakchi-module-loader"
        "$B" sh "$R/hakchi-module-loader" --check
        no_game
        printf '__RECEIPT__'
        """#
        let receipt = "SWIFTHAKCHI_SNES_HAKCHI_MODULE_V1\\nCHALLENGE=\(nonce)\\nCONTEXT=\(before.contextSHA256)\\nHWID=\(before.hwid)\\nSHA256=\(hash)\\nEND\\n"
        let fileLimit = (archive.count + 511) / 512
        let neededBytes = archive.count + 2 * 1024 * 1024
        let replacements: [(String, String)] = [
            ("__FILE_LIMIT__", String(fileLimit)), ("__HASH__", hash), ("__NONCE__", nonce),
            ("__BLOCK__", String(before.capacity.blockSize)), ("__NEEDED__", String(neededBytes)),
            ("__BYTES__", String(archive.count)), ("__RECEIPT__", receipt),
            ("__LOADER_SHA__", expectedLoaderSHA), ("__MANIFEST_SHA__", manifestSHA)
        ]
        for (key, value) in replacements {
            script = script.replacingOccurrences(of: key, with: value)
        }
        guard script.utf8.count <= 65536 else { throw SNESLibraryMenu.failure() }
        return .init(script: script + "\n", body: archive + Data(("END " + nonce + "\n").utf8),
                     challenge: challenge, contextSHA256: before.contextSHA256, hwid: before.hwid, archiveSHA256: hash)
    }
}
