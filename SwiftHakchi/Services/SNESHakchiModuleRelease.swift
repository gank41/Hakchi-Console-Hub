import Foundation
import SWCompression
import SwiftHakchiCore

/// Retrieves the original Hakchi 1.1d modules without embedding game files.
/// Extracting a verified package does not install it on a console.
enum SNESHakchiModuleRelease {
    struct Pins: Sendable {
        var archiveBytes: Int, archiveSHA256: String
        var frontendBytes: Int, frontendSHA256: String
        var coreBytes: Int, coreSHA256: String
    }
    struct Modules: Sendable {
        let frontend: Data, core: Data
    }
    static let url = URL(string: "https://github.com/ClusterM/retroarch-clover/releases/download/1.1d/retroarch_with_cores.zip")!
    static let official = Pins(archiveBytes: 13_987_416,
        archiveSHA256: "7b239b11d2c35686dd7778413744199bcb65f4efc77dbdbd648f1afd1bc8c659",
        frontendBytes: 1_606_173, frontendSHA256: "b45f0ab0fe5331b0e9cc3f1be9de102e698d3eb717db1c68f324b78a2806c0b2",
        coreBytes: 620_001, coreSHA256: "61921c714db23dab8cfe1d0bb80204b7bfeb7c5b0f45cc7ce5b02a815d826e03")

    /// Normal sync and the temporary console check use the same upstream bytes.
    /// When a local source was specified, a bad copy is reported to the caller.
    static func loadForSync(environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> Modules {
        let directory = environment["HC_LOCAL_HMOD_DIRECTORY"], archive = environment["HC_UPSTREAM_HMOD_ARCHIVE"]
        guard directory == nil || archive == nil else { throw SNESLibraryMenu.failure() }
        guard let path = directory ?? archive else { return try await download() }
        guard path.hasPrefix("/"), !path.contains("\0"), path.utf8.count <= 4096 else { throw SNESLibraryMenu.failure() }
        if directory != nil { return try fromLocalModules(directory: URL(fileURLWithPath: path, isDirectory: true)) }
        return try fromLocalArchive(URL(fileURLWithPath: path))
    }

    static func download() async throws -> Modules {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw SNESLibraryMenu.failure() }
        return try extractOfficial(data)
    }
    static func fromLocalArchive(_ url: URL) throws -> Modules {
        guard url.isFileURL, url.path.hasPrefix("/"),
              url.standardizedFileURL == url.resolvingSymlinksInPath() else { throw SNESLibraryMenu.failure() }
        let data = try RecoveryMaterialReader.readFile(at: url, maximumBytes: official.archiveBytes,
                                                       exactBytes: official.archiveBytes)
        return try extractOfficial(data)
    }
    /// Accept the two original module files for an offline diagnostic only.
    /// Each file must match the same upstream pins used for the archive.
    static func fromLocalModules(directory: URL) throws -> Modules {
        guard directory.isFileURL, directory.path.hasPrefix("/"),
              directory.standardizedFileURL == directory.resolvingSymlinksInPath() else { throw SNESLibraryMenu.failure() }
        let frontend = try RecoveryMaterialReader.readFile(at: directory.appendingPathComponent("retroarch.hmod"),
            maximumBytes: official.frontendBytes, exactBytes: official.frontendBytes)
        let core = try RecoveryMaterialReader.readFile(at: directory.appendingPathComponent("snes9x2010.hmod"),
            maximumBytes: official.coreBytes, exactBytes: official.coreBytes)
        guard BackupManifest.digest(frontend) == official.frontendSHA256,
              BackupManifest.digest(core) == official.coreSHA256 else { throw SNESLibraryMenu.failure() }
        return Modules(frontend: frontend, core: core)
    }
    static func extractOfficial(_ archive: Data) throws -> Modules {
        try extract(archive, pins: official)
    }
    /// Adapt only the audited launcher. The original removes every matching
    /// temporary save on the console, including once after gameplay starts.
    static func childWithScopedSaveCleanup(from modules: Modules, verifyDestination: Bool = false) throws -> Data {
        guard modules.frontend.count == official.frontendBytes,
              BackupManifest.digest(modules.frontend) == official.frontendSHA256 else { throw SNESLibraryMenu.failure() }
        let tar = try GzipArchive.unarchive(archive: modules.frontend)
        let child = try RecoveryPayloadValidator.member("bin/retroarch-clover-child", entries: TarContainer.open(container: tar))
        return try protectSRAMPublication(protectSRAMLoad(restrictSaveCleanup(child, expectedSHA256: "7a379ee50a3048ebda0183a309920dc81ba62182cd577a739a5804f4cea983e9")), verifyDestination: verifyDestination)
    }
    /// A failed restore must stop the game before an empty or partial save can
    /// be mistaken for the player's latest progress on exit.
    static func protectSRAMLoad(_ child: Data) throws -> Data {
        guard var script = String(data: child, encoding: .utf8), script.hasPrefix("#!/bin/sh\n") else { throw SNESLibraryMenu.failure() }
        for target in ["rsav", "rsram"] {
            let original = "[ ! -z \"$sram\" ] && [ -f \"$sram\" ] && cp -f \"$sram\" \"$\(target)\""
            let replacement = "if [ ! -z \"$sram\" ] && { [ -e \"$sram\" ] || [ -L \"$sram\" ]; }; then [ -f \"$sram\" ] && [ ! -L \"$sram\" ] || exit 1; cp -f \"$sram\" \"$\(target)\" || exit 1; /mnt/swifthakchi/busybox cmp -s \"$sram\" \"$\(target)\" || exit 1; fi"
            guard script.components(separatedBy: original).count == 2 else { throw SNESLibraryMenu.failure() }
            script = script.replacingOccurrences(of: original, with: replacement)
        }
        return Data(script.utf8)
    }
    /// Publish from temporary storage to a sibling file first, so a failed copy
    /// cannot truncate the previously saved game. Failed stages are retained.
    static let sramPublisher = #"""
    hc_publish_sram() (
      set -eu
      B=/mnt/swifthakchi/busybox
      source=$1; destination=$2
      test -s "$source" && test -f "$source" && test ! -L "$source" || exit 1
      directory=${destination%/*}; name=${destination##*/}
      test "$directory" != "$destination" && test -n "$name" || exit 1
      test -d "$directory" && test ! -L "$directory" || exit 1
      source_id=$("$B" stat -c '%d:%i' "$source") || exit 1
      if test -e "$destination" || test -L "$destination"; then
        test -f "$destination" && test ! -L "$destination" || exit 1
        destination_id=$("$B" stat -c '%d:%i' "$destination") || exit 1
        test "$source_id" != "$destination_id" || exit 1
      fi
      stage="$directory/.$name.hakchi-$$"
      (set -C; : > "$stage") || exit 1
      "$B" dd if="$source" of="$stage" conv=fsync 2>/dev/null || exit 1
      test -f "$stage" && test ! -L "$stage" || exit 1
      "$B" cmp -s "$source" "$stage" || exit 1
      "$B" mv -f "$stage" "$destination" || exit 1
      "$B" sync || exit 1
    )
    """#
    /// Candidate must be packaged under a new startup recipe: changing the
    /// currently pinned child also changes the already-installed loader hash.
    static var verifiedSRAMPublisherCandidate: String {
        sramPublisher.replacingOccurrences(of: "\"$B\" mv -f \"$stage\" \"$destination\" || exit 1\n  \"$B\" sync || exit 1", with: "\"$B\" mv -f \"$stage\" \"$destination\" || exit 1\n  test -f \"$destination\" && test ! -L \"$destination\" || exit 1\n  \"$B\" cmp -s \"$source\" \"$destination\" || exit 1\n  \"$B\" sync || exit 1")
    }
    static func protectSRAMPublication(_ child: Data, verifyDestination: Bool = false) throws -> Data {
        guard var script = String(data: child, encoding: .utf8), script.hasPrefix("#!/bin/sh\n") else { throw SNESLibraryMenu.failure() }
        let original = #"[ ! -z "$sram" ] && [ -f "$rsram" ] && mv -f "$rsram" "$sram""#
        guard script.components(separatedBy: original).count == 2 else { throw SNESLibraryMenu.failure() }
        let replacement = #"if [ ! -z "$sram" ] && [ -f "$rsram" ]; then [ "$rsram" != "$sram" ] || exit 1; hc_publish_sram "$rsram" "$sram" || exit 1; rm -f "$rsram" || exit 1; fi"#
        script = script.replacingOccurrences(of: original, with: replacement)
        script.insert(contentsOf: (verifyDestination ? verifiedSRAMPublisherCandidate : sramPublisher) + "\n", at: script.index(script.startIndex, offsetBy: "#!/bin/sh\n".count))
        return Data(script.utf8)
    }
    static func restrictSaveCleanup(_ child: Data, expectedSHA256: String) throws -> Data {
        guard child.count <= 16384, SNESDataSnapshotChunk.isDigest(expectedSHA256),
              BackupManifest.digest(child) == expectedSHA256,
              var script = String(data: child, encoding: .utf8) else { throw SNESLibraryMenu.failure() }
        let old = "rm -f /var/cache/*.state /var/cache/*.auto /var/cache/*.srm /var/cache/*.sav"
        let later = "sleep 6\n" + old
        guard script.components(separatedBy: old).count == 3,
              script.components(separatedBy: later).count == 2 else { throw SNESLibraryMenu.failure() }
        script = script.replacingOccurrences(of: later, with: "sleep 6\n: # Preserve current-session saves")
        guard script.components(separatedBy: old).count == 2 else { throw SNESLibraryMenu.failure() }
        let preservePending = #"""
        for pending in "$autosave" "$autosave.gz" "$rsram" "$rsav"; do
          if [ -e "$pending" ] || [ -L "$pending" ]; then
            printf '%s\n' 'A previous temporary save needs recovery; it was kept.' >&2
            exit 1
          fi
        done
        """#
        script = script.replacingOccurrences(of: old, with: preservePending)
        return Data(script.utf8)
    }
    static func extract(_ archive: Data, pins: Pins) throws -> Modules {
        guard (1...32 * 1024 * 1024).contains(pins.archiveBytes), archive.count == pins.archiveBytes,
              SNESDataSnapshotChunk.isDigest(pins.archiveSHA256), BackupManifest.digest(archive) == pins.archiveSHA256,
              (1...8 * 1024 * 1024).contains(pins.frontendBytes), (1...8 * 1024 * 1024).contains(pins.coreBytes),
              SNESDataSnapshotChunk.isDigest(pins.frontendSHA256), SNESDataSnapshotChunk.isDigest(pins.coreSHA256) else {
            throw SNESLibraryMenu.failure()
        }
        let info = try ZipContainer.info(container: archive)
        guard info.count <= 64 else { throw SNESLibraryMenu.failure() }
        var total = 0
        for entry in info where entry.type != .directory {
            guard entry.type == .regular, let count = entry.size, (0...16 * 1024 * 1024).contains(count),
                  total <= 32 * 1024 * 1024 - count else { throw SNESLibraryMenu.failure() }
            total += count
        }
        let entries = try ZipContainer.open(container: archive)
        func module(_ name: String, count: Int, sha: String) throws -> Data {
            let found = entries.filter { $0.info.name == name }
            guard found.count == 1, let entry = found.first, entry.info.type == .regular,
                  let data = entry.data, data.count == count, BackupManifest.digest(data) == sha else {
                throw SNESLibraryMenu.failure()
            }
            return data
        }
        return try .init(frontend: module("retroarch.hmod", count: pins.frontendBytes, sha: pins.frontendSHA256),
                         core: module("cores/snes9x2010.hmod", count: pins.coreBytes, sha: pins.coreSHA256))
    }
}
