import Foundation
import Testing
import SWCompression
import SwiftHakchiCore
@testable import SwiftHakchi

struct SNESHakchiModuleRuntimeTests {
    @Test func invalidLocalModuleSelectionFailsWithoutDownloading() async {
        for env in [["HC_LOCAL_HMOD_DIRECTORY": "relative"], ["HC_UPSTREAM_HMOD_ARCHIVE": "relative"],
                    ["HC_LOCAL_HMOD_DIRECTORY": "/tmp/a", "HC_UPSTREAM_HMOD_ARCHIVE": "/tmp/b"]] {
            await #expect(throws: (any Error).self) { try await SNESHakchiModuleRelease.loadForSync(environment: env) }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"] != nil))
    func locallyPinnedModulesProduceTheExpectedRuntime() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"])
        let modules = try await SNESHakchiModuleRelease.loadForSync(environment: ["HC_LOCAL_HMOD_DIRECTORY": path])
        let runtime = try SNESHakchiModuleRuntime.prepare(modules)
        #expect(BackupManifest.digest(runtime.archive) == SNESHakchiModuleRuntime.archiveSHA256)
        #expect(BackupManifest.digest(runtime.manifest) == SNESHakchiModuleRuntime.manifestSHA256)
        #expect(try SNESHakchiModuleRuntime.load(archive: runtime.archive).files.mapValues(\.sha256) == runtime.files.mapValues(\.sha256))
        let candidate = try SNESHakchiModuleRuntime.prepareSavePublicationCandidate(modules)
        #expect(try SNESHakchiModuleRuntime.prepareSavePublicationCandidate(modules).archive == candidate.archive)
        let direct = try SNESHakchiModuleRuntime.prepareDirectModule(modules)
        #expect(try SNESHakchiModuleRuntime.bundledDirectManifest() == direct.manifest)
        #expect(direct.files["hakchi-module/bin/direct-player"]?.sha256 == SNESHakchiModuleRuntime.directOwnerSHA256)
        #expect(direct.files["hakchi-module/bin/snes9x2010"]?.sha256 == candidate.files["hakchi-module/bin/snes9x2010"]?.sha256)
        #expect(try SNESHakchiModuleRuntime.loadDirectModule(archive: direct.archive).files.mapValues(\.sha256) == direct.files.mapValues(\.sha256))
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.load(archive: direct.archive) }
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.loadDirectModule(archive: candidate.archive) }
        let candidateLoader = try SNESHakchiModuleRuntime.savePublicationCandidateLoader()
        #expect(candidateLoader.components(separatedBy: SNESHakchiModuleRuntime.savePublicationCandidateSHA256).count == 3)
        #expect(candidateLoader.contains(SNESHakchiModuleRuntime.savePublicationCandidateManifestSHA256))
        #expect(!candidateLoader.contains(SNESHakchiModuleRuntime.archiveSHA256))
        let child = "hakchi-module/bin/retroarch-clover-child"
        #expect(candidate.files[child]?.sha256 != runtime.files[child]?.sha256)
        #expect(candidate.files.filter { $0.key != child }.mapValues(\.sha256) == runtime.files.filter { $0.key != child }.mapValues(\.sha256))
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.load(archive: candidate.archive) }
        let reopened = try SNESHakchiModuleRuntime.loadSavePublicationCandidate(archive: candidate.archive)
        #expect(reopened.files.mapValues(\.sha256) == candidate.files.mapValues(\.sha256))
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.loadSavePublicationCandidate(archive: runtime.archive) }
        var damaged = candidate.archive; damaged[1024] ^= 1
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.loadSavePublicationCandidate(archive: damaged) }
        var changed = modules.frontend; changed[0] ^= 1
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.prepareSavePublicationCandidate(.init(frontend: changed, core: modules.core)) }
        var changedCore = modules.core; changedCore[0] ^= 1
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.prepareSavePublicationCandidate(.init(frontend: modules.frontend, core: changedCore)) }
    }
    /// Offline input to scripts/check-snes-direct-startup-arm.py. Output is
    /// opt-in, confined to a fresh private folder, and contains no user games.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_DIRECT_STARTUP_FIXTURE"] != nil))
    func exportDirectStartupForARM() throws {
        let env = ProcessInfo.processInfo.environment
        let modules = try SNESHakchiModuleRelease.fromLocalModules(
            directory: URL(fileURLWithPath: try #require(env["HC_LOCAL_HMOD_DIRECTORY"]), isDirectory: true))
        let root = URL(fileURLWithPath: try #require(env["HC_DIRECT_STARTUP_FIXTURE"]), isDirectory: true)
        let folder = root.standardizedFileURL
        guard root.path == folder.resolvingSymlinksInPath().path,
              folder.path.hasPrefix("/private/tmp/"), !FileManager.default.fileExists(atPath: folder.path) else {
            throw SNESLibraryMenu.failure()
        }
        let prepared = try SNESHakchiModuleRuntime.prepareDirectModule(modules)
        let manifest = try SNESStartupAdapterCandidate.moduleManifest(for: 18, modules: modules)
        let loader = try SNESStartupAdapterCandidate.moduleLoader(for: 18)
        let owner = try SNESHakchiModuleRuntime.recoveryOwner()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        for (name, data) in [("archive.tar", prepared.archive), ("hakchi-module-loader", loader),
                             ("hakchi-module-files.sha256", manifest), ("direct-player-v18", owner)] {
            try data.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
        }
    }

    @Test func updatedOwnerIsVerifiedInRAMAndPreviousStartupRemainsReproducible() throws {
        let original = try SNESHakchiModuleRuntime.bundledDirectManifest()
        let corrected = try SNESHakchiModuleRuntime.recoveryManifest(from: original)
        let owner = try SNESHakchiModuleRuntime.recoveryOwner()
        #expect(BackupManifest.digest(owner) == SNESHakchiModuleRuntime.recoveryOwnerSHA256)
        #expect(throws: (any Error).self) { try SNESStartupAdapterCandidate.requireModuleManifest(original, recipe: 18) }
        #expect(throws: (any Error).self) { try SNESStartupAdapterCandidate.requireModuleManifest(corrected, recipe: 17) }
        let legacy = try SNESHakchiModuleRuntime.directModuleLoader()
        let current = try SNESHakchiModuleRuntime.recoveryModuleLoader()
        #expect(!legacy.contains("direct-player-v18"))
        #expect(current.contains(SNESHakchiModuleRuntime.directArchiveSHA256))
        #expect(current.contains(SNESHakchiModuleRuntime.recoveryManifestSHA256))
        #expect(current.contains(SNESHakchiModuleRuntime.recoveryOwnerSHA256))
        #expect(try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: 0x6a0f) == BackupManifest.digest(Data(current.utf8)))
        #expect(try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: 0x6a0e) == BackupManifest.digest(Data(legacy.utf8)))
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.stagingRecoveryOwner(in: "missing stage") }
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.stagingRecoveryOwner(in: legacy + legacy) }
    }

    @Test func preparedRuntimeCacheBuildsOnceAndRetriesFailures() throws {
        enum FixtureError: Error { case failed }
        let cache = SNESHakchiModuleRuntime.PreparedCache()
        var attempts = 0
        #expect(throws: FixtureError.self) {
            try cache.get { attempts += 1; throw FixtureError.failed }
        }
        let expected = SNESHakchiModuleRuntime.Prepared(files: [:], archive: Data("verified".utf8))
        let first = try cache.get { attempts += 1; return expected }
        let second = try cache.get { attempts += 1; return expected }
        #expect(attempts == 2)
        #expect(first.archive == expected.archive && second.archive == expected.archive)
    }
    @Test func simultaneousRuntimePreparationBuildsOnlyOnce() {
        final class Counter: @unchecked Sendable { var count = 0 }
        let cache = SNESHakchiModuleRuntime.PreparedCache(), counter = Counter()
        let expected = SNESHakchiModuleRuntime.Prepared(files: [:], archive: Data("verified".utf8))
        DispatchQueue.concurrentPerform(iterations: 12) { _ in
            _ = try! cache.get {
                counter.count += 1
                Thread.sleep(forTimeInterval: 0.01)
                return expected
            }
        }
        #expect(counter.count == 1)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil))
    func repeatedRuntimePreparationReusesVerifiedMaterialButRejectsChangedModules() throws {
        let path = try #require(ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"])
        let modules = try SNESHakchiModuleRelease.fromLocalArchive(URL(fileURLWithPath: path))
        let start = DispatchTime.now().uptimeNanoseconds
        let first = try SNESHakchiModuleRuntime.prepare(modules)
        let afterFirst = DispatchTime.now().uptimeNanoseconds
        let second = try SNESHakchiModuleRuntime.prepare(modules)
        let afterSecond = DispatchTime.now().uptimeNanoseconds
        #expect(first.archive == second.archive)
        if ProcessInfo.processInfo.environment["HC_RUNTIME_CACHE_BENCHMARK"] == "1" {
            print("Runtime preparation: first \(afterFirst - start) ns; repeated \(afterSecond - afterFirst) ns")
            #expect(afterSecond - afterFirst < (afterFirst - start) / 2)
        }
        var corrupt = modules.frontend; corrupt[0] ^= 1
        #expect(throws: (any Error).self) {
            try SNESHakchiModuleRuntime.prepare(.init(frontend: corrupt, core: modules.core))
        }
    }
    @Test(arguments: ["valid", "missing", "tampered", "symlink"])
    func persistentLoaderVerifiesModuleBeforeMakingItAvailable(_ fault: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let runtime = root.appendingPathComponent("runtime"), data = root.appendingPathComponent("data")
        let support = data.appendingPathComponent("swifthakchi/snes-compat/hmod")
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let names = ["bin/retroarch", "bin/fbgrab", "bin/retroarch-clover", "bin/retroarch-clover-child", "bin/snes9x2010", "libretro/core/snes9x2010_libretro.so", "libretro/retroarch.cfg"]
        var tar = TarWriter()
        for directory in ["hakchi-module", "hakchi-module/bin", "hakchi-module/libretro", "hakchi-module/libretro/core"] { tar.addDirectory(name: directory) }
        var manifest = ""
        for name in names {
            let path = "hakchi-module/" + name, bytes = Data(("fixture " + name).utf8)
            tar.addFile(name: path, contents: bytes, mode: name.hasPrefix("bin/") ? 0o100700 : 0o100600)
            manifest += BackupManifest.digest(bytes) + "  " + runtime.path + "/" + path + "\n"
        }
        let archive = tar.finalize(), hash = BackupManifest.digest(archive)
        let archiveURL = support.appendingPathComponent(hash + ".tar")
        if fault == "symlink" {
            let target = root.appendingPathComponent("other.tar"); try archive.write(to: target)
            try FileManager.default.createSymbolicLink(at: archiveURL, withDestinationURL: target)
        } else if fault != "missing" {
            var contents = archive; if fault == "tampered" { contents[512] ^= 1 }
            try contents.write(to: archiveURL)
        }
        let manifestData = Data(manifest.utf8)
        try manifestData.write(to: runtime.appendingPathComponent("hakchi-module-files.sha256"))
        let bb = runtime.appendingPathComponent("busybox")
        try Data("""
        #!/bin/sh
        case "$1" in
          stat) shift; if test "$1" = -L; then shift; fi; shift; format=$1; shift
            case "$format" in '%u') echo 0;; '%h') /usr/bin/stat -f '%l' "$1";; '%d:%i') echo 1:1;; '%s') /usr/bin/stat -f '%z' "$1";; *) exit 97;; esac;;
          sha256sum) shift; exec /usr/bin/shasum -a 256 "$@";;
          *) exec "$@";;
        esac
        """.utf8).write(to: bb)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bb.path)
        let script = SNESHakchiModuleRuntime.loader.replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path)
            .replacingOccurrences(of: "/var/lib", with: data.path)
            .replacingOccurrences(of: SNESHakchiModuleRuntime.archiveSHA256, with: hash)
            .replacingOccurrences(of: SNESHakchiModuleRuntime.manifestSHA256, with: BackupManifest.digest(manifestData))
            .replacingOccurrences(of: String(SNESHakchiModuleRuntime.archiveBytes), with: String(archive.count))
            .replacingOccurrences(of: "held=\"/proc/$$/fd/7\"", with: "held=\"$P\"")
        let command = root.appendingPathComponent("loader.sh"); try Data(script.utf8).write(to: command)
        func run(_ arg: String? = nil) throws -> Int32 {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = [command.path] + (arg.map { [$0] } ?? [])
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit(); return p.terminationStatus
        }
        let result = try run(), executable = runtime.appendingPathComponent("hakchi-module/bin/retroarch")
        if fault == "valid" {
            #expect(result == 0 && FileManager.default.fileExists(atPath: executable.path))
            try Data("updated settings".utf8).write(to: runtime.appendingPathComponent("hakchi-module/libretro/retroarch.cfg"))
            #expect(try run("--check") == 0)
            let originalExecutable = try Data(contentsOf: executable), outside = root.appendingPathComponent("outside-program")
            try originalExecutable.write(to: outside)
            try FileManager.default.removeItem(at: executable)
            try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: outside)
            #expect(try run("--check") != 0)
            try FileManager.default.removeItem(at: executable)
            try Data("changed program".utf8).write(to: executable)
            #expect(try run("--check") != 0)
        } else if fault == "missing" {
            #expect(result == 0 && !FileManager.default.fileExists(atPath: executable.path))
            #expect(try run("--check") != 0)
        } else { #expect(result != 0 && !FileManager.default.fileExists(atPath: executable.path)) }
    }
    @Test func scriptsUsePrivateRuntimeAndSaveDirectories() throws {
        let core = Data("#!/bin/sh\nexec retroarch-clover snes9x2010 \"$filename\" \"$@\"\n".utf8)
        let child = Data("#!/bin/sh\nHOME=/etc/libretro\nautosave=\"/var/cache/$id.state.auto\"\nsmooth=$(cat /etc/libretro/$filter.smooth)\n".utf8)
        let config = Data("savefile_directory = \"/var/cache\"\nsavestate_directory = \"/var/cache\"\ncache_directory = \"/var/cache\"\n".utf8)
        let entry = try SNESHakchiModuleRuntime.relocateEntry(core)
        let adaptedChild = try SNESHakchiModuleRuntime.relocateChild(child)
        let adaptedConfig = try SNESHakchiModuleRuntime.relocateConfig(config)
        let entryText = String(decoding: entry, as: UTF8.self), childText = String(decoding: adaptedChild, as: UTF8.self)
        #expect(entryText.contains("PATH=/mnt/swifthakchi/hakchi-module/bin:"))
        #expect(entryText.contains("test ! -L \"$cache\""))
        #expect(childText.contains("HOME=/mnt/swifthakchi/hakchi-module/libretro"))
        #expect(childText.contains("/var/cache/swifthakchi-hmod/$id.state.auto"))
        #expect(!childText.contains("/etc/libretro"))
        #expect(String(decoding: adaptedConfig, as: UTF8.self).components(separatedBy: "\"/var/cache/swifthakchi-hmod\"").count == 4)
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.relocateEntry(Data("unexpected".utf8)) }
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.relocateChild(Data("unexpected".utf8)) }
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.relocateConfig(Data("unexpected".utf8)) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil))
    func officialModulesProduceVerifiedIsolatedRuntimeArchive() throws {
        let path = try #require(ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"])
        let modules = try SNESHakchiModuleRelease.extractOfficial(Data(contentsOf: URL(fileURLWithPath: path)))
        let runtime = try SNESHakchiModuleRuntime.prepare(modules)
        #expect(String(decoding: runtime.manifest, as: UTF8.self).contains("  /mnt/swifthakchi/hakchi-module/bin/snes9x2010\n"))
        print("Runtime manifest SHA256: \(BackupManifest.digest(runtime.manifest)); archive bytes: \(runtime.archive.count)")
        #expect(BackupManifest.digest(runtime.archive) == SNESHakchiModuleRuntime.archiveSHA256)
        let reloaded = try SNESHakchiModuleRuntime.load(archive: runtime.archive)
        #expect(reloaded.files.mapValues(\.sha256) == runtime.files.mapValues(\.sha256))
        var changed = runtime.archive; changed[1024] ^= 1
        #expect(throws: (any Error).self) { try SNESHakchiModuleRuntime.load(archive: changed) }
        #expect(runtime.files["hakchi-module/bin/snes9x2010"] != nil)
        #expect(runtime.files["hakchi-module/bin/retroarch"] != nil)
        #expect(runtime.files["hakchi-module/libretro/core/snes9x2010_libretro.so"] != nil)
        #expect(!runtime.files.keys.contains { $0.contains("clover-canoe-shvc") || $0.contains("clover-kachikachi") })
        let entries = try TarContainer.open(container: runtime.archive)
        let regular = entries.filter { $0.info.type == .regular }
        #expect(Set(regular.map(\.info.name)) == Set(runtime.files.keys))
        for item in regular { #expect(item.data == runtime.files[item.info.name]?.bytes) }
        #expect(try SNESHakchiModuleRuntime.prepare(modules).archive == runtime.archive)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil && ProcessInfo.processInfo.environment["HC_SNES_STARTUP_IMAGE"] != nil))
    func embeddedModuleDoesNotFitTheRealColdBootLimit() throws {
        let env = ProcessInfo.processInfo.environment
        let release = try Data(contentsOf: URL(fileURLWithPath: try #require(env["HC_UPSTREAM_HMOD_ARCHIVE"])))
        let runtime = try SNESHakchiModuleRuntime.prepare(SNESHakchiModuleRelease.extractOfficial(release))
        let source = try Data(contentsOf: URL(fileURLWithPath: try #require(env["HC_SNES_STARTUP_IMAGE"])))
        let inspected = try LegacyBootImageBuilder.inspect(source), name = "swifthakchi/hakchi-module.tar"
        let entry = NewcEntry(name: name, fields: [65123, 0o100600, 0, 0, 1, 0, UInt32(runtime.archive.count), 0, 0, 0, 0, UInt32(name.utf8.count + 1), 0], data: runtime.archive)
        let archive = try inspected.archive.updating(replacements: [:], additions: [entry])
        let larger = try LegacyBootImageBuilder.build(source: source, kernel: inspected.kernel, archive: archive, ramdiskEncoding: .lzopCompressed)
        print("Measured startup bytes: current=\(source.count), with-module=\(larger.count), limit=4194304")
        #expect(source.count <= 4 * 1024 * 1024)
        #expect(larger.count > 4 * 1024 * 1024)
    }
}
