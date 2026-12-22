import Foundation
import SwiftHakchiCore

/// A fixed memory-only transfer for a separately verified startup trial.
/// Constructing this request does not open USB or authorize a console action.
enum SNESHakchiModuleTemporaryDelivery {
    struct Request: Sendable {
        let script: String, body: Data, receipt: Data
        func stream() throws -> SNESLibraryCopyStream { try .init(script: script, body: body) }
        func requireReceipt(_ data: Data) throws { guard data == receipt else { throw SNESLibraryInventory.failure() } }
    }
    static func prepare(archive: Data, expected: SNESStartupTrialExpectation, challenge: UUID) throws -> Request {
        try expected.validate()
        let archiveSHA: String, manifestSHA: String, loaderSHA: String
        switch expected.deviceVersion {
        case 0x6a0c:
            archiveSHA = SNESHakchiModuleRuntime.archiveSHA256
            manifestSHA = SNESHakchiModuleRuntime.manifestSHA256
            loaderSHA = try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: expected.deviceVersion)
        case 0x6a0e, 0x6a0f:
            archiveSHA = SNESHakchiModuleRuntime.directArchiveSHA256
            manifestSHA = expected.deviceVersion == 0x6a0f ? SNESHakchiModuleRuntime.recoveryManifestSHA256 : SNESHakchiModuleRuntime.directManifestSHA256
            loaderSHA = try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: expected.deviceVersion)
        case 0x6a0d:
            archiveSHA = SNESHakchiModuleRuntime.savePublicationCandidateSHA256
            manifestSHA = SNESHakchiModuleRuntime.savePublicationCandidateManifestSHA256
            loaderSHA = try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: expected.deviceVersion)
        default: throw SNESLibraryMenu.failure()
        }
        guard archive.count == SNESHakchiModuleRuntime.packageBytes(deviceVersion: expected.deviceVersion),
              BackupManifest.digest(archive) == archiveSHA else { throw SNESLibraryMenu.failure() }
        let nonce = challenge.uuidString
        var script = try SNESLibraryInventoryCommands.prefix(context: expected.runtimeSHA256, hwid: expected.hwid, runtime: expected.runtimeSHA256)
        script += #"""
        T=/tmp
        M=/mnt
        umask 077
        ulimit -f __LIMIT__
        directory "$T"; directory "$M"
        "$B" awk -v t="$T" -v m="$M" '$2==t {a++;if($3!="tmpfs")bad=1} $2==m {b++;if($3!="tmpfs")bad=1} END {exit !(a==1 && b==1 && !bad)}' /proc/mounts
        regular "$R/hakchi-module-loader"
        value=$("$B" sha256sum "$R/hakchi-module-loader"); test "${value%% *}" = __LOADER__
        regular "$R/hakchi-module-files.sha256"
        value=$("$B" sha256sum "$R/hakchi-module-files.sha256"); test "${value%% *}" = __MANIFEST__
        test ! -e "$R/hakchi-module" && test ! -L "$R/hakchi-module" || exit 1
        stage="$R/hakchi-module-stage"
        test ! -e "$stage" && test ! -L "$stage" || exit 1
        inbox="$T/swifthakchi-module-__NONCE__"
        test ! -e "$inbox" && test ! -L "$inbox" || exit 1
        "$B" mkdir -m 0700 "$inbox"; directory "$inbox"
        upload="$inbox/archive.tar"
        set -C; exec 7> "$upload"; set +C
        exec 3<&0
        written=0; remaining=__BYTES__
        while test "$remaining" -ge 512; do
          blocks=$((remaining / 512))
          "$B" dd ibs=512 obs=65536 count="$blocks" <&3 >&7 2>/dev/null
          progress=$("$B" stat -L -c '%s' "/proc/$$/fd/7")
          test "$progress" -gt "$written" && test "$progress" -le __BYTES__ || exit 1
          written=$progress; remaining=$((__BYTES__ - written))
        done
        if test "$remaining" -gt 0; then "$B" dd ibs=1 obs=65536 count="$remaining" <&3 >&7 2>/dev/null; fi
        exec 7>&-
        IFS= read -r ending <&3; test "$ending" = 'END __NONCE__'; exec 3<&-
        regular "$upload"; test "$("$B" stat -c '%s' "$upload")" = __BYTES__
        value=$("$B" sha256sum "$upload"); test "${value%% *}" = __ARCHIVE__
        no_game
        "$B" mkdir -m 0700 "$stage"; directory "$stage"
        "$B" tar -xf "$upload" -C "$stage"
        "$B" sed "s@/mnt/swifthakchi/@$stage/@g" "$R/hakchi-module-files.sha256" | "$B" sha256sum -c - >/dev/null
        test ! -e "$R/hakchi-module" && test ! -L "$R/hakchi-module" || exit 1
        "$B" mv -n "$stage/hakchi-module" "$R/hakchi-module"
        test ! -e "$stage/hakchi-module" && test ! -L "$stage/hakchi-module" || exit 1
        "$B" rmdir "$stage"
        "$B" sh "$R/hakchi-module-loader" --check
        no_game
        regular "$upload"; "$B" rm "$upload"; "$B" rmdir "$inbox"
        printf '__RECEIPT__'
        """#
        if expected.deviceVersion == 0x6a0f { script = try SNESHakchiModuleRuntime.stagingRecoveryOwner(in: script) }
        let receipt = "SWIFTHAKCHI_SNES_TEMPORARY_HAKCHI_MODULE_V1\nCHALLENGE=\(nonce)\nRUNTIME=\(expected.runtimeSHA256)\nSHA256=\(archiveSHA)\nEND\n"
        for (key, value) in [("__LIMIT__", String((archive.count + 511) / 512)), ("__NONCE__", nonce),
                             ("__LOADER__", loaderSHA), ("__MANIFEST__", manifestSHA),
                             ("__ARCHIVE__", archiveSHA), ("__BYTES__", String(archive.count)), ("__RECEIPT__", receipt)] {
            script = script.replacingOccurrences(of: key, with: value)
        }
        guard script.utf8.count <= 65536 else { throw SNESLibraryMenu.failure() }
        return .init(script: script + "\n", body: archive + Data(("END " + nonce + "\n").utf8),
                     receipt: Data(receipt.utf8))
    }
}
