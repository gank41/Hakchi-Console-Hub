import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

@MainActor struct SNESHakchiModuleTemporaryDeliveryTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"] != nil))
    func deliveryRejectsTheOtherStartupRecipe() throws {
        let path = try #require(ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"])
        let modules = try SNESHakchiModuleRelease.fromLocalModules(directory: URL(fileURLWithPath: path, isDirectory: true))
        let old = try SNESHakchiModuleRuntime.prepare(modules), candidate = try SNESHakchiModuleRuntime.prepareSavePublicationCandidate(modules)
        func expected(_ version: UInt16) -> SNESStartupTrialExpectation {
            .init(hwid: String(repeating: "1", count: 32), runtimeSHA256: String(repeating: "a", count: 64),
                  wrapperSHA256: String(repeating: "b", count: 64), deviceVersion: version, menuWrapperSHA256: String(repeating: "c", count: 64))
        }
        let oldRequest = try SNESHakchiModuleTemporaryDelivery.prepare(archive: old.archive, expected: expected(0x6a0c), challenge: UUID())
        let newRequest = try SNESHakchiModuleTemporaryDelivery.prepare(archive: candidate.archive, expected: expected(0x6a0d), challenge: UUID())
        #expect(String(decoding: oldRequest.receipt, as: UTF8.self).contains(SNESHakchiModuleRuntime.archiveSHA256))
        #expect(String(decoding: newRequest.receipt, as: UTF8.self).contains(SNESHakchiModuleRuntime.savePublicationCandidateSHA256))
        #expect(newRequest.script.contains(SNESHakchiModuleRuntime.savePublicationCandidateManifestSHA256))
        #expect(throws: (any Error).self) { try SNESHakchiModuleTemporaryDelivery.prepare(archive: old.archive, expected: expected(0x6a0d), challenge: UUID()) }
        #expect(throws: (any Error).self) { try SNESHakchiModuleTemporaryDelivery.prepare(archive: candidate.archive, expected: expected(0x6a0c), challenge: UUID()) }
    }
    @Test func rejectsUnverifiedModuleAndWrongStartup() throws {
        let expected = SNESStartupTrialExpectation(hwid: String(repeating: "1", count: 32), runtimeSHA256: String(repeating: "b", count: 64), wrapperSHA256: String(repeating: "c", count: 64), deviceVersion: 0x6a0b, menuWrapperSHA256: String(repeating: "d", count: 64))
        #expect(throws: (any Error).self) {
            try SNESHakchiModuleTemporaryDelivery.prepare(archive: Data("invalid".utf8), expected: expected, challenge: UUID())
        }
    }
    private static let fixtureModules: SNESHakchiModuleRelease.Modules? = {
        let env = ProcessInfo.processInfo.environment
        if let path = env["HC_LOCAL_HMOD_DIRECTORY"] {
            return try? SNESHakchiModuleRelease.fromLocalModules(directory: URL(fileURLWithPath: path, isDirectory: true))
        }
        guard let path = env["HC_UPSTREAM_HMOD_ARCHIVE"],
              let release = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return try? SNESHakchiModuleRelease.extractOfficial(release)
    }()
    private static let fixtureRuntime = fixtureModules.flatMap { try? SNESHakchiModuleRuntime.prepare($0) }
    private static let fixtureDirect = fixtureModules.flatMap { try? SNESHakchiModuleRuntime.prepareDirectModule($0) }
    private static let fixtureCandidate = fixtureModules.flatMap { try? SNESHakchiModuleRuntime.prepareSavePublicationCandidate($0) }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil || ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"] != nil), arguments: [UInt16(0x6a0c), UInt16(0x6a0d), UInt16(0x6a0e), UInt16(0x6a0f)], ["valid", "truncated", "damaged", "bad-owner", "persistent-tmp", "persistent-mnt", "collision"])
    func stagesOnlyVerifiedModuleInMemory(_ version: UInt16, _ fault: String) throws {
        if fault == "bad-owner" && version != 0x6a0f { return }
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let prepared: SNESHakchiModuleRuntime.Prepared
        switch version {
        case 0x6a0e, 0x6a0f: prepared = try #require(Self.fixtureDirect)
        case 0x6a0d: prepared = try #require(Self.fixtureCandidate)
        default: prepared = try #require(Self.fixtureRuntime)
        }
        let fixture = SNESLibraryInventoryTests(), nonce = UUID()
        let before = try fixture.parse(fixture.frame(challenge: nonce), challenge: nonce)
        let runtimeHash = String(repeating: "b", count: 64)
        let expected = SNESStartupTrialExpectation(hwid: before.hwid, runtimeSHA256: runtimeHash, wrapperSHA256: String(repeating: "c", count: 64), deviceVersion: version, menuWrapperSHA256: String(repeating: "d", count: 64))
        let request = try SNESHakchiModuleTemporaryDelivery.prepare(archive: prepared.archive, expected: expected, challenge: UUID())
        try request.requireReceipt(request.receipt)
        #expect(throws: (any Error).self) { try request.requireReceipt(request.receipt + Data("extra".utf8)) }
        let data = root.appendingPathComponent("data"), runtime = root.appendingPathComponent("runtime"), temp = root.appendingPathComponent("tmp"), mount = root.appendingPathComponent("mnt")
        for directory in [data, runtime, temp, mount, data.appendingPathComponent("clover")] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let sentinel = Data("existing saves".utf8), settings = data.appendingPathComponent("clover/settings.json")
        try sentinel.write(to: settings)
        let pin = try SNESLibraryCopyCommandsTests().makeRuntime(root: root, data: data, runtime: runtime, fault: "valid")
        let mounts = root.appendingPathComponent("mounts"), baseMounts = try String(contentsOf: mounts, encoding: .utf8)
        try Data((baseMounts + "tmpfs \(temp.path) \(fault == "persistent-tmp" ? "ext4" : "tmpfs") rw 0 0\ntmpfs \(mount.path) \(fault == "persistent-mnt" ? "ext4" : "tmpfs") rw 0 0\n").utf8).write(to: mounts)
        let targetManifest = try version == 0x6a0f ? SNESHakchiModuleRuntime.recoveryManifest(from: prepared.manifest) : prepared.manifest
        if version == 0x6a0f {
            var owner = try SNESHakchiModuleRuntime.recoveryOwner()
            if fault == "bad-owner" { owner[100] ^= 1 }
            try owner.write(to: runtime.appendingPathComponent("direct-player-v18"))
        }
        let manifest = Data(String(decoding: targetManifest, as: UTF8.self).replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).utf8)
        try manifest.write(to: runtime.appendingPathComponent("hakchi-module-files.sha256"))
        let originalLoader = String(decoding: try SNESStartupAdapterCandidate.moduleLoader(for: Int(version) - 0x6a0c + 15), as: UTF8.self)
        let originalManifestSHA = BackupManifest.digest(targetManifest)
        let loader = originalLoader.replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path)
            .replacingOccurrences(of: originalManifestSHA, with: BackupManifest.digest(manifest))
        try Data(loader.utf8).write(to: runtime.appendingPathComponent("hakchi-module-loader"))
        if fault == "collision" { try FileManager.default.createDirectory(at: runtime.appendingPathComponent("hakchi-module"), withIntermediateDirectories: false) }
        let script = request.script.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
            .replacingOccurrences(of: "M=/mnt\n", with: "M=" + mount.path + "\n")
            .replacingOccurrences(of: "stat -L -c '%s' \"/proc/$$/fd/7\"", with: "stat -c '%s' \"$upload\"")
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).replacingOccurrences(of: "/var/lib", with: data.path)
            .replacingOccurrences(of: "/etc/clover", with: root.path).replacingOccurrences(of: "/proc/mounts", with: mounts.path)
            .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: pin)
            .replacingOccurrences(of: runtimeHash, with: BackupManifest.digest(try Data(contentsOf: runtime.appendingPathComponent("runtime-files.sha256"))))
            .replacingOccurrences(of: BackupManifest.digest(Data(originalLoader.utf8)), with: BackupManifest.digest(Data(loader.utf8)))
            .replacingOccurrences(of: originalManifestSHA, with: BackupManifest.digest(manifest))
        let input = root.appendingPathComponent("input"), command = root.appendingPathComponent("stage.sh")
        var inputData = fault == "truncated" ? Data(request.body.prefix(request.body.count / 2)) : request.body
        if fault == "damaged" { inputData[1000] ^= 1 }
        try inputData.write(to: input)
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
        if fault == "valid" {
            #expect(process.terminationStatus == 0, "\(String(decoding: errors, as: UTF8.self))")
            let expectedReply = Data(String(decoding: request.receipt, as: UTF8.self).replacingOccurrences(of: runtimeHash,
                with: BackupManifest.digest(try Data(contentsOf: runtime.appendingPathComponent("runtime-files.sha256")))).utf8)
            #expect(reply == expectedReply)
            #expect(FileManager.default.fileExists(atPath: runtime.appendingPathComponent("hakchi-module/bin/snes9x2010").path))
            if version == 0x6a0f {
                let actual = try Data(contentsOf: runtime.appendingPathComponent("hakchi-module/bin/direct-player"))
                #expect(BackupManifest.digest(actual) == SNESHakchiModuleRuntime.recoveryOwnerSHA256)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty)
        } else {
            #expect(process.terminationStatus != 0)
            #expect(reply.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: runtime.appendingPathComponent("hakchi-module/bin/snes9x2010").path))
            if fault == "collision" { #expect(try FileManager.default.contentsOfDirectory(atPath: temp.path).isEmpty) }
        }
        #expect(!FileManager.default.fileExists(atPath: data.appendingPathComponent("swifthakchi/snes-compat").path))
    }
}
