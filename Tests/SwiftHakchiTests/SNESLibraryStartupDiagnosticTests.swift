import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

private actor SNESLibraryDiagnosticAccess {
    var calls = 0
    func used() { calls += 1 }
}
struct SNESLibraryStartupDiagnosticTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_SNES_CORRECTED_PREP_OPERATION"] != nil && ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"] != nil))
    func preparesCorrectedStartupWithoutOpeningUSB() async throws {
        let env = ProcessInfo.processInfo.environment
        let operation = try #require(env["HC_SNES_CORRECTED_PREP_OPERATION"]), review = try #require(env["HC_SNES_CORRECTED_PREP_REVIEW"])
        let output = URL(fileURLWithPath: try #require(env["HC_SNES_CORRECTED_PREP_OUTPUT"]), isDirectory: true)
        guard output.path.hasPrefix("/"), output.standardizedFileURL == output.resolvingSymlinksInPath(),
              try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty else { throw SNESRuntimeBinding.failure() }
        let modules = try SNESHakchiModuleRelease.fromLocalModules(directory: URL(fileURLWithPath: try #require(env["HC_LOCAL_HMOD_DIRECTORY"]), isDirectory: true))
        let access = SNESLibraryDiagnosticAccess()
        let direct = env["HC_SNES_PREPARE_DIRECT_MODULE"] == "1"
        let command = direct ? "--prepare-snes-persistent-player-startup" : "--prepare-snes-verified-save-startup"
        let result = try #require(try await SNESLibraryStartupDiagnostic.runIfPresent([command, operation, review, output.path],
            loadInputs: { let pins = try PinnedFELInputs.load(); return RecoveryBootInputs(fes1: pins.fes1, uboot: pins.uboot, bootImage: pins.bootImage) },
            loadModules: { modules }, checkHost: { await access.used(); throw SNESRuntimeBinding.failure() }))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])
        #expect(json["USBOpened"] as? Bool == false && json["firmwareWritten"] as? Bool == false)
        let candidate = try SNESStartupAdapterCandidate.load(directory: URL(fileURLWithPath: try #require(json["candidate"] as? String)))
        #expect(candidate.libraryRecipeVersion == (direct ? 18 : 16) && candidate.managementVersion == (direct ? 0x6a0f : 0x6a0d))
        if direct {
            try SNESColdBootPolicy.require(boot1: candidate.material.support.source.preparation.source.boot1, image: candidate.image)
            let entries = try LegacyBootImageBuilder.inspect(candidate.image).archive.entries
            func asset(_ name: String) throws -> Data {
                try #require(entries.first(where: { $0.name == "swifthakchi/" + name })).data
            }
            let owner = try asset("direct-player-v18")
            #expect(BackupManifest.digest(owner) == SNESHakchiModuleRuntime.recoveryOwnerSHA256)
            let runtime = String(decoding: try asset("runtime-files.sha256"), as: UTF8.self)
            #expect(runtime.contains(SNESHakchiModuleRuntime.recoveryOwnerSHA256 + "  /mnt/swifthakchi/direct-player-v18\n"))
            let preparation = String(decoding: try asset("prepare"), as: UTF8.self)
            #expect(preparation.contains("direct-player-v18 runtime-files.sha256; do"))
            #expect(try asset("hakchi-module-loader") == SNESStartupAdapterCandidate.moduleLoader(for: 18))
            #expect(try asset("hakchi-module-files.sha256") == SNESStartupAdapterCandidate.moduleManifest(for: 18, modules: modules))
            // The ARM loader test reserves this space for all additional
            // management files, a copy of each shared library and the desktop.
            func allocated(_ bytes: Int) -> Int { ((bytes + 4095) / 4096) * 4096 }
            let frame = candidate.material.runtime.frame
            var extra = allocated(frame.loader.count) + allocated(frame.libc.count) + 4096
            for line in runtime.split(separator: "\n") {
                let leaf = try #require(line.split(separator: "/").last).description
                if !["busybox", "direct-player-v18", "hakchi-module-loader", "hakchi-module-files.sha256",
                     "ld-linux-armhf.so.3", "libc.so.6", "mcp-template"].contains(leaf) {
                    extra += allocated(try asset(leaf).count)
                }
            }
            extra += allocated(runtime.utf8.count)
            #expect(extra <= 2 * 1024 * 1024)
        }
        #expect(await access.calls == 0)
        try Data(result.utf8).write(to: output.appendingPathComponent("preparation.json"), options: .withoutOverwriting)
    }
    @Test func backupForPlayerRejectsBadInputsBeforeUSB() async throws {
        let host = SNESLibraryDiagnosticAccess(), inputs = SNESLibraryDiagnosticAccess()
        for args in [["--backup-snes-player-startup"], ["--backup-snes-player-startup", "/missing", "invalid", "/tmp"],
                     ["--backup-snes-player-startup", "relative", String(repeating: "a", count: 64), "/tmp"]] {
            await #expect(throws: (any Error).self) {
                try await SNESPlayerBackupDiagnostic.runIfPresent(args, loadInputs: { await inputs.used(); throw SNESRuntimeBinding.failure() },
                    checkHost: { await host.used() })
            }
        }
        #expect(await host.calls == 0)
        #expect(await inputs.calls == 0)
    }

    @Test func correctedStartupCommandsReachInputValidationWithoutUSB() async throws {
        let loaded = SNESLibraryDiagnosticAccess(), host = SNESLibraryDiagnosticAccess(), materialChecks = SNESLibraryDiagnosticAccess()
        let digest = String(repeating: "a", count: 64)
        let names = ["--prepare-snes-verified-save-startup", "--preflight-snes-verified-save-startup", "--test-snes-verified-save-startup", "--check-snes-verified-save-startup"]
        for (index, name) in names.enumerated() {
            let args = [name, "/operation", digest] + Array(repeating: "/candidate", count: index) + ["/output"]
            await #expect(throws: (any Error).self) {
                try await SNESLibraryStartupDiagnostic.runIfPresent(args,
                    loadInputs: { await loaded.used(); throw SNESRuntimeBinding.failure() },
                    requireOperation: { _ in }, checkHost: { await host.used() },
                    progress: { if $0 == .checkingMaterial { await materialChecks.used() } })
            }
        }
        #expect(await loaded.calls == names.count)
        #expect(await materialChecks.calls == names.count)
        #expect(await host.calls == 0)
    }
    @Test(arguments: ["bundled", "bundled-descriptor"])
    func bundledDirectOwnerReachesJournalValidationWithoutUSB(_ owner: String) async throws {
        let digest = String(repeating: "a", count: 64)
        let args = ["--stage-snes-direct-game", "/does-not-exist-hakchi-test", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, owner]
        let host = SNESLibraryDiagnosticAccess()
        do {
            _ = try await SNESLibraryStartupDiagnostic.runIfPresent(args,
                loadInputs: { let pins = try PinnedFELInputs.load(); return RecoveryBootInputs(fes1: pins.fes1, uboot: pins.uboot, bootImage: pins.bootImage) },
                loadModules: { .init(frontend: Data([1]), core: Data([1])) },
                requireOperation: { _ in }, checkHost: { await host.used() })
            Issue.record("A missing journal was accepted")
        } catch {
            #expect(error.localizedDescription == RestoreDirectory.failure().localizedDescription)
        }
        #expect(await host.calls == 0)
    }
    @Test func directRequestsRecognizeTheirShapesWithoutOpeningUSB() async throws {
        let loaded = SNESLibraryDiagnosticAccess(), host = SNESLibraryDiagnosticAccess()
        let digest = String(repeating: "a", count: 64), nonce = UUID().uuidString
        let base = ["/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", nonce]
        let stage = [UUID().uuidString, Data("stage".utf8).base64EncodedString()]
        let direct = [UUID().uuidString, Data("player".utf8).base64EncodedString()]
        let staged = base + stage
        let running = staged + direct
        func command(_ name: String, _ arguments: [String], _ files: String...) -> [String] {
            var result = [name]
            result.append(contentsOf: arguments)
            result.append(contentsOf: files)
            return result
        }
        let commands: [[String]] = [
            command("--stage-snes-direct-game", base, "/owner"),
            command("--stage-snes-direct-player", staged, "/owner"),
            command("--inspect-snes-direct-game", running, "/owner"),
            command("--start-snes-direct-game", running, "/owner"),
            command("--observe-snes-direct-sram", running, "/owner", "/reader"),
            command("--stage-snes-direct-game", base, "bundled"),
            command("--stage-snes-direct-player", staged, "bundled"),
            command("--inspect-snes-direct-game", running, "bundled"),
            command("--start-snes-direct-game", running, "bundled"),
            command("--observe-snes-direct-sram", running, "bundled", "/reader"),
            command("--observe-snes-direct-sram", running, "/owner", "bundled")
        ]
        let withDisplay = commands.map { $0 + ["--display-mode=crt-filter"] }
        #expect(commands.count == 11 && withDisplay.count == 11)
        for args in commands + withDisplay {
            await #expect(throws: (any Error).self) {
                try await SNESLibraryStartupDiagnostic.runIfPresent(args,
                    loadInputs: { await loaded.used(); throw SNESRuntimeBinding.failure() },
                    requireOperation: { _ in }, checkHost: { await host.used() })
            }
        }
        #expect(await loaded.calls == commands.count + withDisplay.count)
        #expect(await host.calls == 0)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_SNES_CONCURRENT_PARENT_COPY"] != nil && ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil))
    func preparesHakchiStartupWithoutOpeningUSB() async throws {
        let env = ProcessInfo.processInfo.environment
        let operation = try #require(env["HC_SNES_CONCURRENT_PARENT_COPY"]), review = try #require(env["HC_SNES_CONCURRENT_PARENT_REVIEW"])
        let archive = try #require(env["HC_UPSTREAM_HMOD_ARCHIVE"])
        let retained = env["HC_SNES_HAKCHI_TRIAL_OUTPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let output = try retained ?? testDirectory()
        defer { if retained == nil { try? FileManager.default.removeItem(at: output) } }
        if retained != nil {
            guard env["HC_SNES_HAKCHI_TRIAL_OUTPUT"]?.hasPrefix("/") == true,
                  output.standardizedFileURL == output.resolvingSymlinksInPath(),
                  try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty else { throw SNESRuntimeBinding.failure() }
        }
        let access = SNESLibraryDiagnosticAccess()
        let result = try #require(try await SNESLibraryStartupDiagnostic.runIfPresent(["--prepare-snes-hakchi-startup", operation, review, output.path],
            loadInputs: { let pins = try PinnedFELInputs.load(); return RecoveryBootInputs(fes1: pins.fes1, uboot: pins.uboot, bootImage: pins.bootImage) },
            loadModules: { try SNESHakchiModuleRelease.extractOfficial(Data(contentsOf: URL(fileURLWithPath: archive))) },
            requireOperation: { _ in }, checkHost: { await access.used(); throw SNESRuntimeBinding.failure() }))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])
        #expect(json["USBOpened"] as? Bool == false && json["firmwareWritten"] as? Bool == false)
        let candidate = try SNESStartupAdapterCandidate.load(directory: URL(fileURLWithPath: try #require(json["candidate"] as? String)))
        #expect(candidate.libraryRecipeVersion == 15)
        #expect(await access.calls == 0)
    }
    @Test func malformedRequestsStopBeforeLoadingRecoveryOrOpeningUSB() async throws {
        let access = SNESLibraryDiagnosticAccess(), digest = String(repeating: "a", count: 64)
        let invalid = [
            ["--prepare-snes-library-startup"],
            ["--prepare-snes-parallel-startup"],
            ["--prepare-snes-combined-startup"],
            ["--prepare-snes-queued-startup"],
            ["--prepare-snes-concurrent-startup"],
            ["--prepare-snes-hakchi-startup"],
            ["--prepare-snes-verified-save-startup"],
            ["--preflight-snes-verified-save-startup"],
            ["--test-snes-verified-save-startup"],
            ["--check-snes-verified-save-startup"],
            ["--prepare-snes-hakchi-startup", "relative", digest, "/out"],
            ["--test-snes-hakchi-startup", "/operation", digest, "/candidate", "/out"],
            ["--stage-snes-hakchi-module"],
            ["--stage-snes-hakchi-module", "relative", digest, "/candidate", "/evidence", "/started"],
            ["--stage-snes-hakchi-game"],
            ["--stage-snes-direct-game"],
            ["--stage-snes-direct-player"],
            ["--inspect-snes-direct-game"],
            ["--start-snes-direct-game"],
            ["--observe-snes-direct-sram"],
            ["--stage-snes-direct-game", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, "relative-owner"],
            ["--stage-snes-direct-game", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, "bundled/other"],
            ["--stage-snes-direct-game", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, "bundled", "--display-mode=unknown"],
            ["--stage-snes-hakchi-game", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, "--display-mode=crt-filter"],
            ["--stage-snes-direct-player", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, UUID().uuidString, "not base64", "/owner"],
            ["--inspect-snes-direct-game", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, UUID().uuidString, "YQ==", "not-a-uuid", "YQ==", "/owner"],
            ["--start-snes-direct-game", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, UUID().uuidString, "YQ==", UUID().uuidString, "not base64", "/owner"],
            ["--observe-snes-direct-sram", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, UUID().uuidString, "YQ==", UUID().uuidString, "YQ==", "/owner", "relative-reader"],
            ["--stage-snes-hakchi-game", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "bad-code", UUID().uuidString],
            ["--inspect-snes-hakchi-game"],
            ["--inspect-snes-hakchi-game", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, UUID().uuidString, "not base64"],
            ["--start-snes-hakchi-game"],
            ["--start-snes-hakchi-game", "/operation", digest, "/candidate", "/evidence", "/started", "/material", digest, "CLV-U-ABCDE", UUID().uuidString, UUID().uuidString, "not base64"],
            ["--prepare-snes-concurrent-startup", "relative", digest, "/out"],
            ["--test-snes-concurrent-startup", "/operation", digest, "/candidate", "/out"],
            ["--prepare-snes-queued-startup", "relative", digest, "/out"],
            ["--test-snes-queued-startup", "/operation", digest, "/candidate", "/out"],
            ["--prepare-snes-combined-startup", "relative", digest, "/out"],
            ["--test-snes-combined-startup", "/operation", digest, "/candidate", "/out"],
            ["--prepare-snes-parallel-startup", "relative", digest, "/out"],
            ["--test-snes-parallel-startup", "/operation", digest, "/candidate", "/out"],
            ["--prepare-snes-library-startup", "relative", digest, "/out"],
            ["--prepare-snes-library-startup", "/operation", "not-a-digest", "/out"],
            ["--test-snes-library-startup", "/operation", digest, "/candidate", "/out"],
            ["--preflight-snes-library-startup", "/operation", digest, "/candidate\u{0}", "/out"],
            ["--check-snes-library-startup", "/operation", digest, "/candidate", "/evidence", "/started", "relative"]]
        for args in invalid {
            await #expect(throws: (any Error).self) {
                try await SNESLibraryStartupDiagnostic.runIfPresent(args, loadInputs: {
                    await access.used(); throw SNESRuntimeBinding.failure()
                }, loadModules: { await access.used(); throw SNESRuntimeBinding.failure() }, checkHost: { await access.used() })
            }
        }
        for mode in ["--inspect", "--write-snes-hakchi-startup", "--install-snes-hakchi-startup", "--write-snes-parallel-startup", "--install-snes-parallel-startup", "--write-snes-combined-startup", "--install-snes-combined-startup", "--write-snes-queued-startup", "--install-snes-queued-startup", "--write-snes-concurrent-startup", "--install-snes-concurrent-startup"] {
            let other = try await SNESLibraryStartupDiagnostic.runIfPresent([mode], loadInputs: {
                await access.used(); throw SNESRuntimeBinding.failure()
            }, checkHost: { await access.used() })
            #expect(other == nil)
        }
        #expect(await access.calls == 0)
    }
}
