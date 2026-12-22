import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

@MainActor struct SNESHakchiModuleDeliveryTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"] != nil))
    func syncDeliveryBindsPackageToStartupVersion() throws {
        let path = try #require(ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"])
        let modules = try SNESHakchiModuleRelease.fromLocalModules(directory: URL(fileURLWithPath: path, isDirectory: true))
        let old = try SNESHakchiModuleRuntime.prepare(modules), updated = try SNESHakchiModuleRuntime.prepareSavePublicationCandidate(modules)
        let fixture = SNESLibraryInventoryTests(), nonce = UUID()
        let before = try fixture.parse(fixture.frame(challenge: nonce), challenge: nonce)
        let runtime = String(repeating: "b", count: 64)
        let oldRequest = try SNESHakchiModuleDelivery.prepare(archive: old.archive, before: before, runtimeSHA256: runtime, challenge: UUID(), deviceVersion: 0x6a0c)
        let direct = try SNESHakchiModuleRuntime.prepareDirectModule(modules)
        let directRequest = try SNESHakchiModuleDelivery.prepare(archive: direct.archive, before: before, runtimeSHA256: runtime, challenge: UUID(), deviceVersion: 0x6a0e)
        #expect(directRequest.archiveSHA256 == SNESHakchiModuleRuntime.directArchiveSHA256)
        #expect(throws: (any Error).self) { try SNESHakchiModuleDelivery.prepare(archive: updated.archive, before: before, runtimeSHA256: runtime, challenge: UUID(), deviceVersion: 0x6a0e) }
        let newRequest = try SNESHakchiModuleDelivery.prepare(archive: updated.archive, before: before, runtimeSHA256: runtime, challenge: UUID(), deviceVersion: 0x6a0d)
        #expect(try SNESHakchiModuleDelivery.Receipt(oldRequest.receipt, request: oldRequest).sha256 == SNESHakchiModuleRuntime.archiveSHA256)
        #expect(try SNESHakchiModuleDelivery.Receipt(newRequest.receipt, request: newRequest).sha256 == SNESHakchiModuleRuntime.savePublicationCandidateSHA256)
        #expect(newRequest.script.contains(SNESHakchiModuleRuntime.savePublicationCandidateManifestSHA256))
        #expect(throws: (any Error).self) { try SNESHakchiModuleDelivery.prepare(archive: old.archive, before: before, runtimeSHA256: runtime, challenge: UUID(), deviceVersion: 0x6a0d) }
        #expect(throws: (any Error).self) { try SNESHakchiModuleDelivery.prepare(archive: updated.archive, before: before, runtimeSHA256: runtime, challenge: UUID(), deviceVersion: 0x6a0c) }
        #expect(throws: (any Error).self) { try SNESHakchiModuleDelivery.prepare(archive: old.archive, before: before, runtimeSHA256: runtime, challenge: UUID(), deviceVersion: 0x6a0e) }
    }
    private static let fixtureModules: SNESHakchiModuleRelease.Modules? = {
        let env = ProcessInfo.processInfo.environment
        if let path = env["HC_LOCAL_HMOD_DIRECTORY"] {
            return try? SNESHakchiModuleRelease.fromLocalModules(directory: URL(fileURLWithPath: path, isDirectory: true))
        }
        guard let path = env["HC_UPSTREAM_HMOD_ARCHIVE"], let release = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return try? SNESHakchiModuleRelease.extractOfficial(release)
    }()
    private static let fixtureRuntime = fixtureModules.flatMap { try? SNESHakchiModuleRuntime.prepare($0) }
    private static let fixtureDirect = fixtureModules.flatMap { try? SNESHakchiModuleRuntime.prepareDirectModule($0) }
    private static let fixtureCandidate = fixtureModules.flatMap { try? SNESHakchiModuleRuntime.prepareSavePublicationCandidate($0) }
    @Test func rejectsUnverifiedModuleBytes() throws {
        let fixture = SNESLibraryInventoryTests(), nonce = UUID()
        let inventory = try fixture.parse(fixture.frame(challenge: nonce), challenge: nonce)
        #expect(throws: (any Error).self) {
            try SNESHakchiModuleDelivery.prepare(archive: Data("not a module".utf8), before: inventory,
                runtimeSHA256: String(repeating: "b", count: 64), challenge: UUID())
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil || ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"] != nil), arguments: [UInt16(0x6a0c), UInt16(0x6a0d), UInt16(0x6a0e), UInt16(0x6a0f)], ["valid", "already-installed", "bad-existing", "truncated", "no-loader"])
    func transfersOnlyTheVerifiedModuleWithoutChangingGames(_ version: UInt16, _ fault: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let prepared: SNESHakchiModuleRuntime.Prepared, originalLoader: String
        switch version {
        case 0x6a0f: prepared = try #require(Self.fixtureDirect); originalLoader = try SNESHakchiModuleRuntime.recoveryModuleLoader()
        case 0x6a0e: prepared = try #require(Self.fixtureDirect); originalLoader = try SNESHakchiModuleRuntime.directModuleLoader()
        case 0x6a0d: prepared = try #require(Self.fixtureCandidate); originalLoader = try SNESHakchiModuleRuntime.savePublicationCandidateLoader()
        default: prepared = try #require(Self.fixtureRuntime); originalLoader = SNESHakchiModuleRuntime.loader
        }
        let payload = prepared.archive, archiveSHA = BackupManifest.digest(payload)
        let targetManifest = try version == 0x6a0f ? SNESHakchiModuleRuntime.recoveryManifest(from: prepared.manifest) : prepared.manifest
        let manifestSHA = BackupManifest.digest(targetManifest)
        let fixture = SNESLibraryInventoryTests(), nonce = UUID()
        let before = try fixture.parse(fixture.frame(challenge: nonce), challenge: nonce)
        let runtimeHash = String(repeating: "b", count: 64)
        let request = try SNESHakchiModuleDelivery.prepare(archive: payload, before: before, runtimeSHA256: runtimeHash, challenge: UUID(), deviceVersion: version)
        let data = root.appendingPathComponent("data"), runtime = root.appendingPathComponent("runtime")
        for directory in [data, runtime, data.appendingPathComponent("clover")] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let settings = data.appendingPathComponent("clover/settings.json"), sentinel = Data("existing games and saves".utf8)
        try sentinel.write(to: settings)
        _ = try SNESLibraryCopyCommandsTests().makeRuntime(root: root, data: data, runtime: runtime, fault: "valid")
        let busybox = runtime.appendingPathComponent("busybox")
        var shim = try String(contentsOf: busybox, encoding: .utf8)
        shim = shim.replacingOccurrences(of: "case \"$3\" in\n", with: "case \"$3\" in\n      '%d:%i') exec /usr/bin/stat -f '%d:%i' \"$4\";;\n")
        try Data(shim.utf8).write(to: busybox)
        let pin = BackupManifest.digest(Data(shim.utf8))
        try Data((pin + "  " + busybox.path + "\n").utf8).write(to: runtime.appendingPathComponent("runtime-files.sha256"))
        if version == 0x6a0f {
            var owner = try SNESHakchiModuleRuntime.recoveryOwner()
            if fault == "bad-owner" { owner[100] ^= 1 }
            try owner.write(to: runtime.appendingPathComponent("direct-player-v18"))
        }
        let manifest = Data(String(decoding: targetManifest, as: UTF8.self).replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).utf8)
        try manifest.write(to: runtime.appendingPathComponent("hakchi-module-files.sha256"))
        let loader = originalLoader.replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path)
            .replacingOccurrences(of: "/var/lib", with: data.path)
            .replacingOccurrences(of: manifestSHA, with: BackupManifest.digest(manifest))
            .replacingOccurrences(of: "held=\"/proc/$$/fd/7\"", with: "held=\"$P\"")
            .replacingOccurrences(of: "stat -L -c '%d:%i'", with: "stat -c '%d:%i'")
        if fault != "no-loader" { try Data(loader.utf8).write(to: runtime.appendingPathComponent("hakchi-module-loader")) }
        let destination = data.appendingPathComponent("swifthakchi/snes-compat/hmod/" + archiveSHA + ".tar")
        if fault == "already-installed" || fault == "bad-existing" {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (fault == "already-installed" ? payload : sentinel).write(to: destination)
        }
        let script = request.script.replacingOccurrences(of: "stat -L -c '%s' \"/proc/$$/fd/7\"", with: "stat -c '%s' \"$stage\"")
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).replacingOccurrences(of: "/var/lib", with: data.path)
            .replacingOccurrences(of: "/etc/clover", with: root.path).replacingOccurrences(of: "/proc/mounts", with: root.appendingPathComponent("mounts").path)
            .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: pin)
            .replacingOccurrences(of: runtimeHash, with: BackupManifest.digest(try Data(contentsOf: runtime.appendingPathComponent("runtime-files.sha256"))))
            .replacingOccurrences(of: BackupManifest.digest(Data(originalLoader.utf8)), with: BackupManifest.digest(Data(loader.utf8)))
            .replacingOccurrences(of: manifestSHA, with: BackupManifest.digest(manifest))
        let input = root.appendingPathComponent("input"), command = root.appendingPathComponent("delivery.sh")
        try (fault == "truncated" ? Data(request.body.prefix(request.body.count / 2)) : request.body).write(to: input)
        try Data(script.utf8).write(to: command)
        let process = Process(), stdin = try FileHandle(forReadingFrom: input), stdout = Pipe(), stderr = Pipe()
        defer { try? stdin.close() }
        process.executableURL = URL(fileURLWithPath: "/bin/sh"); process.arguments = [command.path]
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = stderr
        try process.run()
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: deadline); defer { deadline.cancel() }
        let reply = stdout.fileHandleForReading.readDataToEndOfFile(), errors = stderr.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        #expect(try Data(contentsOf: settings) == sentinel)
        if fault == "valid" || fault == "already-installed" {
            #expect(process.terminationStatus == 0, "\(String(decoding: errors, as: UTF8.self))")
            #expect(try Data(contentsOf: destination) == payload)
            #expect(try SNESHakchiModuleDelivery.Receipt(reply, request: request).sha256 == archiveSHA)
            #expect(FileManager.default.fileExists(atPath: runtime.appendingPathComponent("hakchi-module/bin/snes9x2010").path))
            if version == 0x6a0f {
                let actual = try Data(contentsOf: runtime.appendingPathComponent("hakchi-module/bin/direct-player"))
                #expect(BackupManifest.digest(actual) == SNESHakchiModuleRuntime.recoveryOwnerSHA256)
            }
        } else {
            #expect(process.terminationStatus != 0)
            if fault == "bad-existing" { #expect(try Data(contentsOf: destination) == sentinel) }
            else { #expect(!FileManager.default.fileExists(atPath: destination.path)) }
        }
        #expect(!FileManager.default.fileExists(atPath: data.appendingPathComponent("swifthakchi/snes-v2/active-menu").path))
    }
}
