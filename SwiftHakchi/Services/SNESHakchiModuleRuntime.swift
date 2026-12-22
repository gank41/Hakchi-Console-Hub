import Foundation
import SWCompression
import SwiftHakchiCore

/// Builds an isolated runtime from the audited Hakchi modules. This is local
/// material only: it neither installs the archive nor authorizes a console boot.
enum SNESHakchiModuleRuntime {
    static let root = "/mnt/swifthakchi/hakchi-module"
    static let archiveSHA256 = "dbedfcdcb0a1bc969584a0380d47a566f6dffa6288af9783422bc6c3f135d07e"
    static let manifestSHA256 = "f1bd65ab5c933cd3ed1d37071f7e340dce95d22df4ad106f8c0ca8b63e93f1c2"
    static let archiveBytes = 3_625_984
    static let savePublicationCandidateSHA256 = "235886c91d33011a4686b90ee09e7f615999d954c7cb24446cff5deba06bc901"
    static let savePublicationCandidateManifestSHA256 = "a50818be6173f7208422703398a9feb2630a78eeee2bb9bd34227822fdafd026"
    static let directArchiveBytes = 3_960_320
    static let directArchiveSHA256 = "9134c4c42365da7858c59d80a64a226b451b79e186c545658eba01b863806c03"
    static let directManifestSHA256 = "9f5bd035da0eb4837a54b8b12e46ff0512608dbe1361f598e27ccc2f3a0c2c75"
    static let directOwnerSHA256 = "d23f3a7b223ce435062ecaae09c15324ca8e047af93914ece43aa41dba3c661c"
    // Keep the installed v17 archive byte-identical. The v18 startup supplies
    // the updated launcher to the private RAM stage before full verification.
    static let recoveryOwnerSHA256 = "d38e15bc25c13da932362506aadf2bb47b996ba9a33e2d3bcb9dc70de06986e9"
    static let recoveryManifestSHA256 = "562942057ac2754612369d80462e8837d2411258dc0b4ef387edb8720b2082f7"
    static let directDevices: Set<UInt16> = [0x6a0e, 0x6a0f]
    private static let directCache = PreparedCache()

    static func packageBytes(deviceVersion: UInt16) -> Int {
        directDevices.contains(deviceVersion) ? directArchiveBytes : archiveBytes
    }

    private static let saveRoot = "/var/cache/swifthakchi-hmod"
    static let archivePath = "/var/lib/swifthakchi/snes-compat/hmod/" + archiveSHA256 + ".tar"
    /// Called after the persistent data volume is mounted. A missing optional
    /// package leaves the ordinary menu alone; malformed content fails closed.
    static let loader: String = (#"""
    #!/bin/sh
    set -eu
    set -o pipefail
    umask 077
    R=/mnt/swifthakchi
    B="$R/busybox"
    P=__ARCHIVE__
    M="$R/hakchi-module-files.sha256"
    regular() { test -f "$1" && test ! -L "$1" && test "$("$B" stat -c '%h' "$1")" = 1 && test "$("$B" stat -c '%u' "$1")" = 0; }
    directory() { test -d "$1" && test ! -L "$1" && test "$("$B" stat -c '%u' "$1")" = 0; }
    regular "$M"
    value=$("$B" sha256sum "$M"); test "${value%% *}" = __MANIFEST_SHA__
    check_immutable() {
      directory "$R/hakchi-module"
      directory "$R/hakchi-module/bin"; directory "$R/hakchi-module/libretro"; directory "$R/hakchi-module/libretro/core"
      for p in "$R/hakchi-module/bin/retroarch" "$R/hakchi-module/bin/fbgrab" "$R/hakchi-module/bin/retroarch-clover" "$R/hakchi-module/bin/retroarch-clover-child" "$R/hakchi-module/bin/snes9x2010" "$R/hakchi-module/libretro/core/snes9x2010_libretro.so"; do regular "$p"; done
      "$B" awk '$2 ~ /\/hakchi-module\/bin\// || $2 ~ /\/hakchi-module\/libretro\/core\// {print;n++} END {if(n!=6)exit 1}' "$M" | "$B" sha256sum -c - >/dev/null
    }
    if test "${1:-}" = --check; then test "$#" = 1; check_immutable; exit 0; fi
    test "$#" = 0
    if test -e "$R/hakchi-module" || test -L "$R/hakchi-module"; then check_immutable; exit 0; fi
    if test ! -e "$P" && test ! -L "$P"; then exit 0; fi
    for d in /var/lib /var/lib/swifthakchi /var/lib/swifthakchi/snes-compat /var/lib/swifthakchi/snes-compat/hmod; do directory "$d"; done
    regular "$P"
    test "$("$B" stat -c '%s' "$P")" = __ARCHIVE_BYTES__
    exec 7< "$P"
    held="/proc/$$/fd/7"
    test "$("$B" stat -c '%d:%i' "$P")" = "$("$B" stat -L -c '%d:%i' "$held")"
    value=$("$B" sha256sum "$held"); test "${value%% *}" = __ARCHIVE_SHA__
    stage="$R/hakchi-module-stage"
    test ! -e "$stage" && test ! -L "$stage"
    "$B" mkdir -m 0700 "$stage"
    "$B" tar -xf "$held" -C "$stage"
    "$B" sed "s@/mnt/swifthakchi/@$stage/@g" "$M" | "$B" sha256sum -c - >/dev/null
    regular "$P"
    test "$("$B" stat -c '%d:%i' "$P")" = "$("$B" stat -L -c '%d:%i' "$held")"
    exec 7<&-
    test ! -e "$R/hakchi-module" && test ! -L "$R/hakchi-module"
    "$B" mv -n "$stage/hakchi-module" "$R/hakchi-module"
    test ! -e "$stage/hakchi-module" && test ! -L "$stage/hakchi-module"
    "$B" rmdir "$stage"
    check_immutable
    """# + "\n")
        .replacingOccurrences(of: "__ARCHIVE__", with: archivePath)
        .replacingOccurrences(of: "__MANIFEST_SHA__", with: manifestSHA256)
        .replacingOccurrences(of: "__ARCHIVE_SHA__", with: archiveSHA256)
        .replacingOccurrences(of: "__ARCHIVE_BYTES__", with: String(archiveBytes))
    struct File: Sendable {
        let bytes: Data, executable: Bool
        var sha256: String { BackupManifest.digest(bytes) }
    }
    struct Prepared: Sendable {
        let files: [String: File], archive: Data
        var manifest: Data {
            Data(files.keys.sorted().map { files[$0]!.sha256 + "  /mnt/swifthakchi/" + $0 + "\n" }.joined().utf8)
        }
    }
    /// A prepared runtime is determined entirely by the pinned module bytes.
    /// Keep it only for this process; every caller still verifies its inputs.
    final class PreparedCache: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Prepared?
        func get(_ build: () throws -> Prepared) throws -> Prepared {
            lock.lock(); defer { lock.unlock() }
            if let value { return value }
            let prepared = try build()
            value = prepared
            return prepared
        }
    }
    private static let preparedCache = PreparedCache()
    private static let publicationCandidateCache = PreparedCache()

    static func relocateEntry(_ bytes: Data) throws -> Data {
        guard var text = String(data: bytes, encoding: .utf8),
              text.components(separatedBy: "#!/bin/sh\n").count == 2,
              text.hasPrefix("#!/bin/sh\n"),
              text.components(separatedBy: "exec retroarch-clover snes9x2010 \"$filename\" \"$@\"").count == 2 else {
            throw SNESLibraryMenu.failure()
        }
        let setup = #"""
        #!/bin/sh
        PATH=/mnt/swifthakchi/hakchi-module/bin:/usr/bin:/bin:/usr/sbin:/sbin
        export PATH
        cache=/var/cache/swifthakchi-hmod
        if test -e "$cache" || test -L "$cache"; then
          test -d "$cache" && test ! -L "$cache" || exit 1
        else
          mkdir -m 0700 "$cache" || exit 1
        fi
        test "$(/mnt/swifthakchi/busybox stat -c '%u %a' "$cache")" = '0 700' || exit 1
        """# + "\n"
        text.replaceSubrange(text.startIndex..<text.index(text.startIndex, offsetBy: "#!/bin/sh\n".count), with: setup)
        return Data(text.utf8)
    }

    static func relocateChild(_ bytes: Data) throws -> Data {
        guard var text = String(data: bytes, encoding: .utf8),
              text.components(separatedBy: "HOME=/etc/libretro").count == 2,
              text.contains("/etc/libretro/"), text.contains("/var/cache/") else { throw SNESLibraryMenu.failure() }
        text = text.replacingOccurrences(of: "HOME=/etc/libretro", with: "HOME=" + root + "/libretro")
            .replacingOccurrences(of: "/etc/libretro/", with: root + "/libretro/")
            .replacingOccurrences(of: "/var/cache/", with: saveRoot + "/")
        return Data(text.utf8)
    }

    static func relocateConfig(_ bytes: Data) throws -> Data {
        guard var text = String(data: bytes, encoding: .utf8) else { throw SNESLibraryMenu.failure() }
        for key in ["savefile_directory", "savestate_directory", "cache_directory"] {
            guard text.components(separatedBy: key + " = \"/var/cache\"").count == 2 else { throw SNESLibraryMenu.failure() }
        }
        text = text.replacingOccurrences(of: "\"/var/cache\"", with: "\"" + saveRoot + "\"")
        return Data(text.utf8)
    }

    static func prepare(_ modules: SNESHakchiModuleRelease.Modules) throws -> Prepared {
        try checkModules(modules)
        return try preparedCache.get { try buildVerified(modules) }
    }

    /// Offline candidate only. Existing startup recipes pin the original
    /// archive and cannot load this package without an explicit migration.
    static func prepareSavePublicationCandidate(_ modules: SNESHakchiModuleRelease.Modules) throws -> Prepared {
        try checkModules(modules)
        return try publicationCandidateCache.get { try buildVerified(modules, verifyDestination: true) }
    }

    /// Paired only with a new startup recipe and the candidate archive. The
    /// existing recipe keeps its original loader and archive identifiers.
    static func savePublicationCandidateLoader() throws -> String {
        guard loader.components(separatedBy: archiveSHA256).count == 3,
              loader.components(separatedBy: manifestSHA256).count == 2 else { throw SNESLibraryMenu.failure() }
        return loader.replacingOccurrences(of: archiveSHA256, with: savePublicationCandidateSHA256)
            .replacingOccurrences(of: manifestSHA256, with: savePublicationCandidateManifestSHA256)
    }
    /// Needed to reconstruct a previously reviewed startup, even on an offline Mac.
    static func bundledDirectManifest() throws -> Data {
        guard let url = Bundle.appBundle.url(forResource: "module-files", withExtension: "sha256", subdirectory: "SNESCompatibilityDirectOwner") else { throw SNESLibraryMenu.failure() }
        let bytes = try RecoveryMaterialReader.readFile(at: url, maximumBytes: 64 * 1024)
        try SNESStartupAdapterCandidate.requireModuleManifest(bytes, recipe: 17)
        return bytes
    }

    static func recoveryOwner() throws -> Data {
        guard let url = Bundle.appBundle.url(forResource: "direct-player-v18", withExtension: nil,
                                             subdirectory: "SNESCompatibilityDirectOwner") else { throw SNESLibraryMenu.failure() }
        let bytes = try RecoveryMaterialReader.readFile(at: url, maximumBytes: 256 * 1024)
        let elf = try ARMRuntimeELF(data: bytes)
        guard BackupManifest.digest(bytes) == recoveryOwnerSHA256, elf.type == 2,
              elf.interpreter == nil, elf.dependencies.isEmpty else { throw SNESLibraryMenu.failure() }
        return bytes
    }

    static func recoveryManifest(from manifest: Data) throws -> Data {
        try SNESStartupAdapterCandidate.requireModuleManifest(manifest, recipe: 17)
        let updated = Data(String(decoding: manifest, as: UTF8.self)
            .replacingOccurrences(of: directOwnerSHA256, with: recoveryOwnerSHA256).utf8)
        try SNESStartupAdapterCandidate.requireModuleManifest(updated, recipe: 18)
        return updated
    }

    static func prepareDirectModule(_ modules: SNESHakchiModuleRelease.Modules) throws -> Prepared {
        let original = try prepareSavePublicationCandidate(modules)
        return try directCache.get {
            guard let url = Bundle.appBundle.url(forResource: "direct-player", withExtension: nil, subdirectory: "SNESCompatibilityDirectOwner"),
                  let config = original.files["hakchi-module/libretro/retroarch.cfg"] else { throw SNESLibraryMenu.failure() }
            let owner = try RecoveryMaterialReader.readFile(at: url, maximumBytes: 256 * 1024)
            let elf = try ARMRuntimeELF(data: owner)
            guard BackupManifest.digest(owner) == directOwnerSHA256, elf.type == 2, elf.interpreter == nil, elf.dependencies.isEmpty else { throw SNESLibraryMenu.failure() }
            let base = try SNESHakchiTemporaryDirectFrontend.moduleBaseConfiguration(config.bytes)
            var files = original.files
            let bin = "hakchi-module/bin/"
            files[bin + "direct-player"] = .init(bytes: owner, executable: true)
            files[bin + "direct-snes9x2010"] = .init(bytes: Data(SNESDirectModuleLauncher.entry.utf8), executable: true)
            files[bin + "direct.cfg"] = .init(bytes: base.configuration, executable: false)
            for mode in ["pixel-perfect", "keep-aspect-ratio", "crt-filter"] {
                let display = try SNESHakchiTemporaryDirectFrontend.moduleDisplay(runtime: original, base: base, mode: mode)
                files[bin + "direct-" + mode + ".cfg"] = .init(bytes: display.configuration, executable: false)
                files[bin + "direct-overlay-" + mode + ".cfg"] = .init(bytes: display.overlay, executable: false)
            }
            let prepared = Prepared(files: files, archive: try makeArchive(files))
            guard prepared.archive.count == directArchiveBytes, BackupManifest.digest(prepared.archive) == directArchiveSHA256,
                  BackupManifest.digest(prepared.manifest) == directManifestSHA256 else { throw SNESLibraryMenu.failure() }
            return prepared
        }
    }

    static func directModuleLoader() throws -> String {
        // Verify all pinned launcher inputs. The earlier wrapper can rewrite
        // its own settings, which are separate from these direct-player files.
        let oldCount = "if(n!=6)"
        let oldPattern = #"$2 ~ /\/hakchi-module\/libretro\/core\//"#
        guard loader.components(separatedBy: oldCount).count == 2, loader.components(separatedBy: oldPattern).count == 2 else { throw SNESLibraryMenu.failure() }
        return loader.replacingOccurrences(of: archiveSHA256, with: directArchiveSHA256)
            .replacingOccurrences(of: manifestSHA256, with: directManifestSHA256)
            .replacingOccurrences(of: String(archiveBytes), with: String(directArchiveBytes))
            .replacingOccurrences(of: oldPattern, with: oldPattern + #" || $2 ~ /\/joypad_autoconf\/clovercon[12]\.cfg$/ || $2 ~ /\/overlay\/scanlines\.png$/"#)
            .replacingOccurrences(of: oldCount, with: "if(n!=18)")
    }

    // After authenticating the original archive, replace only the pinned
    // launcher. Check the full final tree before it becomes visible to the menu.
    static func stagingRecoveryOwner(in script: String) throws -> String {
        let marker = #""$B" sed "s@/mnt/swifthakchi/@$stage/@g""#
        guard script.components(separatedBy: marker).count == 2 else { throw SNESLibraryMenu.failure() }
        let install = #"""
        owner="$R/direct-player-v18"
        target="$stage/hakchi-module/bin/direct-player"
        regular "$owner"; regular "$target"
        value=$("$B" sha256sum "$owner"); test "${value%% *}" = \#(recoveryOwnerSHA256)
        value=$("$B" sha256sum "$target"); test "${value%% *}" = \#(directOwnerSHA256)
        "$B" cp "$owner" "$target"
        "$B" chmod 0700 "$target"
        regular "$target"
        """#
        return script.replacingOccurrences(of: marker, with: install + "\n" + marker)
    }

    static func recoveryModuleLoader() throws -> String {
        try stagingRecoveryOwner(in: directModuleLoader()
            .replacingOccurrences(of: directManifestSHA256, with: recoveryManifestSHA256))
    }

    static func temporaryLoaderSHA(deviceVersion: UInt16) throws -> String {
        switch deviceVersion {
        case 0x6a0f: return BackupManifest.digest(Data(try recoveryModuleLoader().utf8))
        case 0x6a0e: return BackupManifest.digest(Data(try directModuleLoader().utf8))
        case 0x6a0c: return BackupManifest.digest(Data(loader.utf8))
        case 0x6a0d: return BackupManifest.digest(Data(try savePublicationCandidateLoader().utf8))
        default: throw SNESLibraryMenu.failure()
        }
    }

    private static func checkModules(_ modules: SNESHakchiModuleRelease.Modules) throws {
        let pins = SNESHakchiModuleRelease.official
        guard modules.frontend.count == pins.frontendBytes, BackupManifest.digest(modules.frontend) == pins.frontendSHA256,
              modules.core.count == pins.coreBytes, BackupManifest.digest(modules.core) == pins.coreSHA256 else { throw SNESLibraryMenu.failure() }
    }

    private static func buildVerified(_ modules: SNESHakchiModuleRelease.Modules, verifyDestination: Bool = false) throws -> Prepared {
        let frontend = try TarContainer.open(container: GzipArchive.unarchive(archive: modules.frontend))
        let core = try TarContainer.open(container: GzipArchive.unarchive(archive: modules.core))
        var files: [String: File] = [:]
        func add(_ source: String, _ destination: String, in entries: [TarEntry], executable: Bool = false,
                 transform: (Data) throws -> Data = { $0 }) throws {
            guard destination.hasPrefix("hakchi-module/"), destination.utf8.count < 100,
                  !destination.split(separator: "/").contains(".."), files[destination] == nil else { throw SNESLibraryMenu.failure() }
            let data = try transform(RecoveryPayloadValidator.member(source, entries: entries))
            guard !data.isEmpty, data.count <= 4 * 1024 * 1024 else { throw SNESLibraryMenu.failure() }
            files[destination] = .init(bytes: data, executable: executable)
        }
        try add("bin/retroarch", "hakchi-module/bin/retroarch", in: frontend, executable: true)
        try add("bin/fbgrab", "hakchi-module/bin/fbgrab", in: frontend, executable: true)
        try add("bin/retroarch-clover", "hakchi-module/bin/retroarch-clover", in: frontend, executable: true)
        let child = try relocateChild(SNESHakchiModuleRelease.childWithScopedSaveCleanup(from: modules, verifyDestination: verifyDestination))
        files["hakchi-module/bin/retroarch-clover-child"] = .init(bytes: child, executable: true)
        try add("bin/snes9x2010", "hakchi-module/bin/snes9x2010", in: core, executable: true, transform: relocateEntry)
        try add("etc/libretro/core/snes9x2010_libretro.so", "hakchi-module/libretro/core/snes9x2010_libretro.so", in: core, executable: true)
        try add("etc/libretro/info/snes9x2010_libretro.info", "hakchi-module/libretro/info/snes9x2010_libretro.info", in: core)
        for entry in frontend where entry.info.type == .regular && entry.info.name.hasPrefix("etc/libretro/") {
            let tail = String(entry.info.name.dropFirst("etc/libretro/".count))
            if tail.hasPrefix("core/") || tail.hasPrefix("info/") || tail.hasPrefix("system/") { continue }
            try add(entry.info.name, "hakchi-module/libretro/" + tail, in: frontend,
                    transform: tail == "retroarch.cfg" ? relocateConfig : { $0 })
        }
        guard (1...64).contains(files.count), files.values.reduce(0, { $0 + $1.bytes.count }) < 5 * 1024 * 1024 else { throw SNESLibraryMenu.failure() }
        let archive = try makeArchive(files)
        let prepared = Prepared(files: files, archive: archive)
        if verifyDestination {
            guard archive.count == archiveBytes, BackupManifest.digest(archive) == savePublicationCandidateSHA256,
                  BackupManifest.digest(prepared.manifest) == savePublicationCandidateManifestSHA256 else { throw SNESLibraryMenu.failure() }
            return prepared
        }
        guard archive.count == archiveBytes, BackupManifest.digest(archive) == archiveSHA256,
              BackupManifest.digest(prepared.manifest) == manifestSHA256 else { throw SNESLibraryMenu.failure() }
        return prepared
    }

    /// Reopens only the exact runtime derived from the pinned upstream modules.
    static func load(archive: Data) throws -> Prepared {
        try load(archive: archive, expectedSHA256: archiveSHA256, expectedManifestSHA256: manifestSHA256)
    }

    /// Inspect the separately pinned candidate without accepting it as the
    /// package required by existing installations.
    static func loadSavePublicationCandidate(archive: Data) throws -> Prepared {
        try load(archive: archive, expectedSHA256: savePublicationCandidateSHA256,
                 expectedManifestSHA256: savePublicationCandidateManifestSHA256)
    }

    static func loadDirectModule(archive: Data) throws -> Prepared {
        try load(archive: archive, expectedSHA256: directArchiveSHA256, expectedManifestSHA256: directManifestSHA256)
    }

    private static func load(archive: Data, expectedSHA256: String, expectedManifestSHA256: String) throws -> Prepared {
        let isDirect = expectedSHA256 == directArchiveSHA256
        guard archive.count == (isDirect ? directArchiveBytes : archiveBytes), BackupManifest.digest(archive) == expectedSHA256 else { throw SNESLibraryMenu.failure() }
        var executable: Set<String> = ["hakchi-module/bin/retroarch", "hakchi-module/bin/fbgrab",
            "hakchi-module/bin/retroarch-clover", "hakchi-module/bin/retroarch-clover-child",
            "hakchi-module/bin/snes9x2010", "hakchi-module/libretro/core/snes9x2010_libretro.so"]
        if isDirect { executable.formUnion(["hakchi-module/bin/direct-player", "hakchi-module/bin/direct-snes9x2010"]) }
        var files: [String: File] = [:], names = Set<String>()
        for entry in try TarContainer.open(container: archive) {
            let name = entry.info.name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard name == "hakchi-module" || name.hasPrefix("hakchi-module/"),
                  !name.split(separator: "/").contains(".."), names.insert(name).inserted else { throw SNESLibraryMenu.failure() }
            if entry.info.type == .directory { continue }
            guard entry.info.type == .regular, let bytes = entry.data, !bytes.isEmpty,
                  bytes.count <= 4 * 1024 * 1024, files[name] == nil else { throw SNESLibraryMenu.failure() }
            files[name] = .init(bytes: bytes, executable: executable.contains(name))
        }
        guard executable.isSubset(of: Set(files.keys)), (1...64).contains(files.count) else { throw SNESLibraryMenu.failure() }
        let prepared = Prepared(files: files, archive: archive)
        guard BackupManifest.digest(prepared.manifest) == expectedManifestSHA256 else { throw SNESLibraryMenu.failure() }
        return prepared
    }

    private static func makeArchive(_ files: [String: File]) throws -> Data {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("hakchi-module-" + UUID().uuidString + ".tar")
        guard FileManager.default.createFile(atPath: path.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw SNESLibraryMenu.failure() }
        defer { try? FileManager.default.removeItem(at: path) }
        let handle = try FileHandle(forWritingTo: path)
        defer { try? handle.close() }
        var writer = SWCompression.TarWriter(fileHandle: handle, force: .ustar)
        var directories = Set<String>()
        for name in files.keys {
            var parts = name.split(separator: "/").map(String.init); parts.removeLast()
            for n in 1...parts.count { directories.insert(parts.prefix(n).joined(separator: "/")) }
        }
        for directory in directories.sorted() {
            var info = TarEntryInfo(name: directory, type: .directory)
            info.permissions = Permissions(rawValue: 0o700); info.ownerID = 0; info.groupID = 0; info.modificationTime = Date(timeIntervalSince1970: 0)
            try writer.append(TarEntry(info: info, data: nil))
        }
        for name in files.keys.sorted() {
            guard let file = files[name] else { throw SNESLibraryMenu.failure() }
            var info = TarEntryInfo(name: name, type: .regular)
            info.permissions = Permissions(rawValue: file.executable ? 0o700 : 0o600); info.ownerID = 0; info.groupID = 0; info.modificationTime = Date(timeIntervalSince1970: 0)
            try writer.append(TarEntry(info: info, data: file.bytes))
        }
        try writer.finalize(); try handle.close()
        let archive = try Data(contentsOf: path)
        guard archive.count <= 6 * 1024 * 1024 else { throw SNESLibraryMenu.failure() }
        return archive
    }
}
