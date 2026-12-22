import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

@MainActor struct SNESHakchiTemporaryDirectLaunchTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"] != nil), arguments: [UInt16(0x6a0c), UInt16(0x6a0d)])
    func directTrialChecksTheMatchingStartupPackage(_ version: UInt16) throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"]), isDirectory: true)
        let modules = try SNESHakchiModuleRelease.fromLocalModules(directory: directory)
        let owner = try SNESHakchiTemporaryDirectLaunch.bundledOwner()
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1), row = initial.rows[0]
        let special = SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [special], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
            selected: [row.game.code], structure: .init(), order: .title)
        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.hakchiModuleMenu(artwork: art), nonce = UUID(), challenge = UUID()
        let expected = SNESStartupTrialExpectation(hwid: String(repeating: "1", count: 32), runtimeSHA256: String(repeating: "a", count: 64),
            wrapperSHA256: String(repeating: "b", count: 64), deviceVersion: version, menuWrapperSHA256: String(repeating: "c", count: 64))
        let stage = try SNESHakchiTemporaryGameDelivery.prepare(menu: menu, code: row.game.code, nonce: nonce, expected: expected, challenge: challenge,
            direct: .init(modules: modules, owner: owner))
        let player = try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner,
            nonce: nonce, stageChallenge: challenge, stageReceipt: stage.receipt, expected: expected, challenge: UUID(), directEntry: true)
        let runtime = try version == 0x6a0d ? SNESHakchiModuleRuntime.prepareSavePublicationCandidate(modules) : SNESHakchiModuleRuntime.prepare(modules)
        #expect(player.plan.moduleFiles.mapValues(\.sha256) == runtime.files.mapValues(\.sha256))
        #expect(player.script.contains(try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: version)))
        #expect(stage.script.contains(try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: version)))
        #expect(throws: (any Error).self) {
            try SNESHakchiTemporaryDirectLaunch.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner, nonce: nonce, deviceVersion: 0x6a0e)
        }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"] != nil))
    func descriptorTrialBindsVerifiedGameToGeneratedEntry() throws {
        let env = ProcessInfo.processInfo.environment
        let owner = try SNESHakchiTemporaryDirectLaunch.bundledOwner(.descriptor)
        try SNESHakchiTemporaryDirectLaunch.validateOwner(owner)
        #expect(BackupManifest.digest(owner) == SNESHakchiTemporaryDirectLaunch.descriptorTrialOwnerSHA256)
        let modulesPath = URL(fileURLWithPath: try #require(env["HC_LOCAL_HMOD_DIRECTORY"]), isDirectory: true)
        let modules = try SNESHakchiModuleRelease.fromLocalModules(directory: modulesPath)
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let altered = root.appendingPathComponent("altered", isDirectory: true)
        try FileManager.default.createDirectory(at: altered, withIntermediateDirectories: false)
        var modified = modules.frontend; modified[0] ^= 1
        try modified.write(to: altered.appendingPathComponent("retroarch.hmod"))
        try modules.core.write(to: altered.appendingPathComponent("snes9x2010.hmod"))
        #expect(throws: (any Error).self) { try SNESHakchiModuleRelease.fromLocalModules(directory: altered) }
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: modulesPath)
        #expect(throws: (any Error).self) { try SNESHakchiModuleRelease.fromLocalModules(directory: link) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1), row = initial.rows[0]
        let special = SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [special], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
            selected: [row.game.code], structure: .init(), order: .title)
        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.hakchiModuleMenu(artwork: art), nonce = UUID()
        let plan = try SNESHakchiTemporaryDirectLaunch.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner, nonce: nonce)
        let game = try SNESHakchiTemporaryGame.prepareDirect(menu: menu, code: row.game.code, nonce: nonce, modules: modules, owner: owner)
        let digest = try #require(plan.files["compat/alien3.smc"]?.sha256)
        let script = try #require(String(data: game.launcher, encoding: .utf8))
        #expect(script.contains("HC_TRIAL_ROM_SHA256=" + digest))
        #expect(script.contains("$profile/200.srm"))
        #expect(script.contains(SNESHakchiTemporaryDirectLaunch.descriptorTrialOwnerSHA256))
        #expect(!script.contains("$profile/alien3.srm"))
        let inventory = SNESLibraryInventoryTests(), observed = UUID()
        let before = try inventory.parse(inventory.frame(challenge: observed), challenge: observed)
        let expected = SNESStartupTrialExpectation(hwid: before.hwid, runtimeSHA256: String(repeating: "b", count: 64),
            wrapperSHA256: String(repeating: "c", count: 64), deviceVersion: 0x6a0c, menuWrapperSHA256: String(repeating: "d", count: 64))
        let stageChallenge = UUID()
        let staged = try SNESHakchiTemporaryGameDelivery.prepare(menu: menu, code: row.game.code, nonce: nonce,
            expected: expected, challenge: stageChallenge, direct: .init(modules: modules, owner: owner))
        let playerChallenge = UUID()
        let player = try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner,
            nonce: nonce, stageChallenge: stageChallenge, stageReceipt: staged.receipt, expected: expected, challenge: playerChallenge, directEntry: true)
        let proof = SNESHakchiTemporaryGameHandoff.DirectProof(modules: modules, owner: owner, challenge: playerChallenge, receipt: player.receipt)
        _ = try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: row.game.code, nonce: nonce,
            stageChallenge: stageChallenge, stageReceipt: staged.receipt, expected: expected, challenge: UUID(), direct: proof)
        let reader = try SNESTemporarySRAMObservation.bundledHelper()
        let challenge = UUID()
        let observation = try SNESTemporarySRAMObservation.prepare(direct: player, directReceipt: player.receipt,
            helper: reader, daemonPID: 77, challenge: challenge)
        #expect(observation.script.contains(nonce.uuidString + " " + challenge.uuidString + " --descriptor-save)"))
        #expect(observation.script.contains(BackupManifest.digest(reader)))
        let alteredProof = SNESHakchiTemporaryGameHandoff.DirectProof(modules: modules, owner: try SNESHakchiTemporaryDirectLaunch.bundledOwner(),
            challenge: playerChallenge, receipt: player.receipt)
        #expect(throws: (any Error).self) {
            try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: row.game.code, nonce: nonce,
                stageChallenge: stageChallenge, stageReceipt: staged.receipt, expected: expected, challenge: UUID(), direct: alteredProof)
        }
    }
    @Test func consoleTestedDirectOwnerIsAvailableInTheAppBundle() throws {
        let url = try #require(Bundle.module.url(forResource: "trial-menu-owner", withExtension: nil, subdirectory: "SNESCompatibilityDirectOwner"))
        let bytes = try Data(contentsOf: url)
        #expect(BackupManifest.digest(bytes) == SNESRAMMenuSignalTrialBuilder.ownerSHA256)
        #expect(bytes.range(of: Data("/Users/".utf8)) == nil)
        #expect(bytes.range(of: Data("/Development/NES".utf8)) == nil)
        let elf = try ARMRuntimeELF(data: bytes)
        #expect(elf.type == 2 && elf.interpreter == nil && elf.dependencies.isEmpty)
        #expect(try SNESHakchiTemporaryDirectLaunch.bundledOwner() == bytes)
        var changed = bytes; changed[128] ^= 1
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectLaunch.validateOwner(changed) }
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectLaunch.validateOwner(Data(bytes.dropLast())) }
    }
    @Test(.enabled(if: (ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil || ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"] != nil) && ["HC_MENU_SIGNAL_OWNER", "HC_SNES_TRIAL_MATERIAL", "HC_SNES_TRIAL_REVIEW", "HC_SNES_TRIAL_CODE", "HC_SNES_TRIAL_EXPECTED_ROM_SHA256", "HC_SNES_TRIAL_FRESH_OUTPUT"].allSatisfy { ProcessInfo.processInfo.environment[$0] != nil }))
    func rebuildsDirectReviewFromUnchangedLocalGameFiles() throws {
        let env = ProcessInfo.processInfo.environment
        let output = URL(fileURLWithPath: try #require(env["HC_SNES_TRIAL_FRESH_OUTPUT"]), isDirectory: true)
        let outputDirectory = try RestoreDirectory(output)
        try #require(try outputDirectory.names().isEmpty)
        // The old package is read only to reconstruct a review. Every current
        // source is recaptured and byte-compared before a new live review is
        // sealed; the stale review itself cannot be used to stage a game.
        let material = try SNESLibraryMaterial.load(directory: URL(fileURLWithPath: try #require(env["HC_SNES_TRIAL_MATERIAL"])),
            expectedReviewSHA256: try #require(env["HC_SNES_TRIAL_REVIEW"]), sourcePolicy: .frozenRecovery)
        let sources = try material.menu.sources.map { old in
            let captured = try SNESLibrarySourceFile.capture(directory: URL(fileURLWithPath: old.directory), name: old.name, maximum: max(1, old.byteCount))
            guard captured.0.byteCount == old.byteCount, captured.0.sha256 == old.sha256 else { throw SNESLibraryMenu.failure() }
            return captured.0
        }
        let old = material.menu
        let current = SNESLibraryMenu(description: old.description, files: old.files, objects: old.objects, sources: sources,
            manifest: old.manifest, sourceSHA256: BackupManifest.digest(try SNESLibraryMenu.encode(sources)))
        let code = try #require(env["HC_SNES_TRIAL_CODE"])
        // This one-game trial must account for every non-stock game and every
        // source. A recovery package with missing sources must not become a
        // purported live review merely because its recapture loop was empty.
        let imported = current.description.placements.filter { $0.kind == "compat" || $0.kind == "import" }
        try #require(imported.count == 1 && imported[0].code == code && imported[0].kind == "compat" && sources.count == 3)
        let placement = imported[0]
        let rom = try #require(placement.rom.flatMap { current.objects[$0] })
        let expectedROM = try #require(env["HC_SNES_TRIAL_EXPECTED_ROM_SHA256"])
        try #require(SNESDataSnapshotChunk.isDigest(expectedROM) && BackupManifest.digest(rom) == expectedROM)
        let romSources = sources.filter { $0.sha256 == BackupManifest.digest(rom) && $0.byteCount == rom.count && ["sfc", "smc"].contains(URL(fileURLWithPath: $0.name).pathExtension.lowercased()) }
        let metadata = sources.filter { $0.name == code + ".desktop" }
        let artwork = sources.filter { $0.name == code + ".png" }
        try #require(romSources.count == 1 && metadata.count == 1 && artwork.count == 1)
        try #require(romSources[0].directory == metadata[0].directory && metadata[0].directory == artwork[0].directory)
        let modules: SNESHakchiModuleRelease.Modules
        if let directory = env["HC_LOCAL_HMOD_DIRECTORY"] { modules = try SNESHakchiModuleRelease.fromLocalModules(directory: URL(fileURLWithPath: directory, isDirectory: true)) }
        else { modules = try SNESHakchiModuleRelease.fromLocalArchive(URL(fileURLWithPath: try #require(env["HC_UPSTREAM_HMOD_ARCHIVE"]))) }
        let owner = try Data(contentsOf: URL(fileURLWithPath: try #require(env["HC_MENU_SIGNAL_OWNER"])))
        let versionText = env["HC_SNES_TRIAL_DEVICE_VERSION"] ?? "0x6a0c"
        guard ["0x6a0c", "0x6a0d"].contains(versionText) else { throw SNESLibraryMenu.failure() }
        let version: UInt16 = versionText == "0x6a0d" ? 0x6a0d : 0x6a0c
        let nonce = UUID(), game = try SNESHakchiTemporaryGame.prepareDirect(menu: current, code: code, nonce: nonce, modules: modules, owner: owner, deviceVersion: version)
        try #require(game.code != code && game.rom == rom && !game.rom.isEmpty && !game.launcher.isEmpty)
        let expected = SNESStartupTrialExpectation(hwid: String(repeating: "1", count: 32), runtimeSHA256: String(repeating: "a", count: 64),
            wrapperSHA256: String(repeating: "b", count: 64), deviceVersion: version, menuWrapperSHA256: String(repeating: "c", count: 64))
        let stageChallenge = UUID(), stage = try SNESHakchiTemporaryGameDelivery.prepare(menu: current, code: code, nonce: nonce,
            expected: expected, challenge: stageChallenge, direct: .init(modules: modules, owner: owner))
        let playerChallenge = UUID(), player = try SNESHakchiTemporaryDirectDelivery.prepare(menu: current, code: code, modules: modules,
            owner: owner, nonce: nonce, stageChallenge: stageChallenge, stageReceipt: stage.receipt, expected: expected, challenge: playerChallenge, directEntry: true)
        let proof = SNESHakchiTemporaryGameHandoff.DirectProof(modules: modules, owner: owner, challenge: playerChallenge, receipt: player.receipt)
        _ = try SNESHakchiTemporaryMenuSwitch.prepare(menu: current, code: code, nonce: nonce, stageChallenge: stageChallenge,
            stageReceipt: stage.receipt, expected: expected, mcpPID: 100, daemonPID: 101, challenge: UUID(), direct: proof)
        let fresh = try SNESLibraryMaterial.freezeModule(menu: current, in: output)
        let result = try JSONSerialization.data(withJSONObject: ["material": fresh.directory.path, "reviewSHA256": fresh.reviewSHA256, "code": code, "romSHA256": expectedROM], options: [.prettyPrinted, .sortedKeys])
        try result.write(to: output.appendingPathComponent("fresh-result.json"), options: .atomic)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil))
    func temporaryMenuEntryStartsTheReviewedDirectOwner() throws {
        let env = ProcessInfo.processInfo.environment
        let modules = try SNESHakchiModuleRelease.fromLocalArchive(URL(fileURLWithPath: try #require(env["HC_UPSTREAM_HMOD_ARCHIVE"])))
        let owner = try SNESHakchiTemporaryDirectLaunch.bundledOwner()
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1), row = initial.rows[0]
        let special = SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [special], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
            selected: [row.game.code], structure: .init(), order: .title)
        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.hakchiModuleMenu(artwork: art), nonce = UUID()
        let plan = try SNESHakchiTemporaryDirectLaunch.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner, nonce: nonce)
        let game = try SNESHakchiTemporaryGame.prepareDirect(menu: menu, code: row.game.code, nonce: nonce, modules: modules, owner: owner)
        // A mode-specific trial must stage its own config and overlay, while
        // the original tested trial retains its existing five-file layout.
        let crtPlan = try SNESHakchiTemporaryDirectLaunch.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner, nonce: nonce, displayMode: "crt-filter")
        let crtGame = try SNESHakchiTemporaryGame.prepareDirect(menu: menu, code: row.game.code, nonce: nonce, modules: modules, owner: owner, displayMode: "crt-filter")
        let display = try SNESHakchiTemporaryDirectFrontend.prepareDisplay(runtime: SNESHakchiModuleRuntime.prepare(modules), base: plan.configuration, nonce: nonce, mode: "crt-filter")
        #expect(plan.files.count == 5 && crtPlan.files.count == 7)
        #expect(crtPlan.files["compat/retroarch.cfg"]?.bytes == display.configuration)
        #expect(crtPlan.files["compat/display-" + nonce.uuidString + ".cfg"]?.bytes == display.overlay)
        #expect(crtPlan.files["compat/scanlines-" + nonce.uuidString + ".png"]?.bytes == display.scanlines)
        #expect(String(decoding: crtGame.launcher, as: UTF8.self).contains("crt-filter"))
        let observed = UUID(), inventory = SNESLibraryInventoryTests()
        let before = try inventory.parse(inventory.frame(challenge: observed), challenge: observed)
        let expected = SNESStartupTrialExpectation(hwid: before.hwid, runtimeSHA256: String(repeating: "b", count: 64), wrapperSHA256: String(repeating: "c", count: 64), deviceVersion: 0x6a0c, menuWrapperSHA256: String(repeating: "d", count: 64))
        let challenge = UUID()
        let staged = try SNESHakchiTemporaryGameDelivery.prepare(menu: menu, code: row.game.code, nonce: nonce, expected: expected, challenge: challenge, direct: .init(modules: modules, owner: owner))
        let legacyStage = try SNESHakchiTemporaryGameDelivery.prepare(menu: menu, code: row.game.code, nonce: nonce, expected: expected, challenge: challenge)
        #expect(staged.game.launcher == game.launcher)
        #expect(staged.receipt != legacyStage.receipt)
        let runBase = root.appendingPathComponent("run"), run = runBase.appendingPathComponent("swifthakchi")
        let mountRoot = root.appendingPathComponent("mnt"), runtime = mountRoot.appendingPathComponent("swifthakchi"), temp = root.appendingPathComponent("temp")
        for d in [run, runtime, temp] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: temp.appendingPathComponent("game/profile"), withIntermediateDirectories: true)
        for (name, file) in plan.files {
            let target = run.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.bytes.write(to: target)
            try FileManager.default.setAttributes([.posixPermissions: file.executable ? 0o700 : 0o600], ofItemAtPath: target.path)
        }
        for (name, file) in plan.moduleFiles {
            let target = runtime.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.bytes.write(to: target)
        }
        let mounts = root.appendingPathComponent("mounts")
        try Data("tmpfs \(runBase.path) tmpfs rw 0 0\ntmpfs \(mountRoot.path) tmpfs rw 0 0\ntmpfs \(temp.path) tmpfs rw 0 0\n".utf8).write(to: mounts)
        let busybox = runtime.appendingPathComponent("busybox")
        let shim = "#!/bin/sh\ncase \"$1\" in sha256sum) shift; exec /usr/bin/shasum -a 256 \"$@\";; readlink) case \"$*\" in */fd/*) printf '%s\\n' 'anon_inode:[eventfd]';; *) printf '%s\\n' /usr/bin/clover-mcp;; esac;; pidof) if test \"$2\" = clover-mcp; then printf '101\\n'; exit 0; fi; exit 1;; stat) shift; test \"$1\" = -c; case \"$2\" in '%u %a') exec /usr/bin/stat -f '0 %Lp' \"$3\";; '%u %h %a %s') exec /usr/bin/stat -f '0 %l %Lp %z' \"$3\";; '%s') exec /usr/bin/stat -f '%z' \"$3\";; *) exit 90;; esac;; env) shift; printf 'OWNER %s\\n' \"$*\";; *) c=$1; shift; exec \"$c\" \"$@\";; esac\n"
        try Data(shim.utf8).write(to: busybox); try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        let source = try #require(String(data: game.launcher, encoding: .utf8))
        #expect(source.contains(SNESHakchiTemporaryDirectLauncher.temporaryReentry))
        let script = source.replacingOccurrences(of: "M=/mnt", with: "M=" + mountRoot.path)
            .replacingOccurrences(of: "U=/run", with: "U=" + runBase.path)
            .replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path)
            .replacingOccurrences(of: "/run/swifthakchi", with: run.path)
            .replacingOccurrences(of: "/proc/mounts", with: mounts.path)
            .replacingOccurrences(of: "/tmp/swifthakchi-hakchi-game-" + nonce.uuidString, with: temp.path + "/game")
            .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: BackupManifest.digest(Data(shim.utf8)))
        let output = Pipe(), p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        let baseArguments = ["-c", script, "sh", "--wait-transition-fd", "14", "--start-transition-fd", "15", "--finish-transition-fd", "16"]
        p.arguments = baseArguments + ["--title-code", game.code, "--save-data-backing-file", "/var/lib/clover/profiles/0/\(game.code)/cartridge.sram"]
        let wrongSave = Process(); wrongSave.executableURL = p.executableURL
        wrongSave.arguments = baseArguments + ["--title-code", game.code, "--save-data-backing-file", "/var/lib/clover/profiles/0/CLV-U-WRONG/cartridge.sram"]
        wrongSave.standardOutput = FileHandle.nullDevice; wrongSave.standardError = FileHandle.nullDevice
        try wrongSave.run(); wrongSave.waitUntilExit()
        #expect(wrongSave.terminationStatus != 0)
        #expect(!FileManager.default.fileExists(atPath: run.appendingPathComponent("trial-launch-1.claim").path))

        // Execute the mode-specific launcher against an isolated fake console filesystem.
        for (name, file) in crtPlan.files {
            let target = run.appendingPathComponent(name)
            try file.bytes.write(to: target)
            try FileManager.default.setAttributes([.posixPermissions: file.executable ? 0o700 : 0o600], ofItemAtPath: target.path)
        }
        let crtSource = try #require(String(data: crtGame.launcher, encoding: .utf8))
        let crtScript = crtSource.replacingOccurrences(of: "M=/mnt", with: "M=" + mountRoot.path)
            .replacingOccurrences(of: "U=/run", with: "U=" + runBase.path)
            .replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path)
            .replacingOccurrences(of: "/run/swifthakchi", with: run.path)
            .replacingOccurrences(of: "/proc/mounts", with: mounts.path)
            .replacingOccurrences(of: "/tmp/swifthakchi-hakchi-game-" + nonce.uuidString, with: temp.path + "/game")
            .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: BackupManifest.digest(Data(shim.utf8)))
        let crtArguments = ["-c", crtScript, "sh", "--wait-transition-fd", "14", "--start-transition-fd", "15", "--finish-transition-fd", "16", "--title-code", game.code, "--save-data-backing-file", "/var/lib/clover/profiles/0/\(game.code)/cartridge.sram"]
        func runCRT(_ options: [String]) throws -> (Int32, String) {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = crtArguments + options
            process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
            try process.run()
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: bytes, as: UTF8.self))
        }
        #expect(try runCRT(["--video-mode", "pixel-perfect"]).0 != 0)
        #expect(try runCRT(["--video-mode", "crt-filter", "--decorative-frame-path", "/tmp/frame.png"]).0 != 0)
        let stagedOverlay = run.appendingPathComponent("compat/display-" + nonce.uuidString + ".cfg")
        try Data("changed".utf8).write(to: stagedOverlay)
        #expect(try runCRT(["--video-mode", "crt-filter"]).0 != 0)
        try display.overlay.write(to: stagedOverlay)
        let crtResult = try runCRT(["--video-mode", "crt-filter"])
        #expect(crtResult.0 == 0)
        #expect(crtResult.1.contains(run.path + "/compat/trial-menu-owner 14 15 16"))
        #expect(try Data(contentsOf: run.appendingPathComponent("compat/scanlines-" + nonce.uuidString + ".png")) == display.scanlines)
        try FileManager.default.removeItem(at: run.appendingPathComponent("trial-launch-1.claim"))
        for (name, file) in plan.files {
            let target = run.appendingPathComponent(name)
            try file.bytes.write(to: target)
            try FileManager.default.setAttributes([.posixPermissions: file.executable ? 0o700 : 0o600], ofItemAtPath: target.path)
        }

        p.standardOutput = output; p.standardError = FileHandle.nullDevice
        try p.run(); let reply = output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        #expect(String(decoding: reply, as: UTF8.self).contains(run.path + "/compat/trial-menu-owner 14 15 16"))
        let events = "OWNER_START\nPOWER_READY\nWAIT_BEGIN\nWAIT_DONE\nGAME_STARTED\nSIGNAL_RECEIVED\nTRANSITION_BEGIN\nGAME_REAPED\nTRANSITION_FINISH\nOWNER_RETURN\n"
        try Data(events.utf8).write(to: run.appendingPathComponent("trial-owner-lifecycle"))
        try Data("321\n".utf8).write(to: run.appendingPathComponent("trial-emulator.pid"))
        let save = temp.appendingPathComponent("game/profile/alien3.srm"), saveBytes = Data(repeating: 0x5a, count: 8192)
        try saveBytes.write(to: save)
        let repeatLaunch = Process(), repeatOutput = Pipe(); repeatLaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        repeatLaunch.arguments = p.arguments; repeatLaunch.standardOutput = repeatOutput; repeatLaunch.standardError = FileHandle.nullDevice
        try repeatLaunch.run(); let repeated = repeatOutput.fileHandleForReading.readDataToEndOfFile(); repeatLaunch.waitUntilExit()
        #expect(repeatLaunch.terminationStatus == 0)
        #expect(String(decoding: repeated, as: UTF8.self).contains(run.path + "/compat/trial-menu-owner 14 15 16"))
        #expect(try Data(contentsOf: save) == saveBytes)
        try FileManager.default.removeItem(at: save)
        try Data("changed".utf8).write(to: run.appendingPathComponent("compat/retroarch.cfg"))
        let second = Process(), secondOutput = Pipe(); second.executableURL = URL(fileURLWithPath: "/bin/sh")
        second.arguments = p.arguments; second.standardOutput = secondOutput; second.standardError = FileHandle.nullDevice
        try second.run(); let afterChange = secondOutput.fileHandleForReading.readDataToEndOfFile(); second.waitUntilExit()
        #expect(second.terminationStatus != 0 && afterChange.isEmpty)
        try #require(plan.files["compat/retroarch.cfg"]).bytes.write(to: run.appendingPathComponent("compat/retroarch.cfg"))
        let sentinel = root.appendingPathComponent("existing-save")
        try Data("existing save".utf8).write(to: sentinel)
        try FileManager.default.createSymbolicLink(at: temp.appendingPathComponent("game/profile/alien3.srm"), withDestinationURL: sentinel)
        let third = Process(), thirdOutput = Pipe(); third.executableURL = URL(fileURLWithPath: "/bin/sh")
        third.arguments = p.arguments; third.standardOutput = thirdOutput; third.standardError = FileHandle.nullDevice
        try third.run(); let afterLink = thirdOutput.fileHandleForReading.readDataToEndOfFile(); third.waitUntilExit()
        #expect(third.terminationStatus != 0 && afterLink.isEmpty)
        #expect(try Data(contentsOf: sentinel) == Data("existing save".utf8))
        let directChallenge = UUID()
        let directStage = try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner,
            nonce: nonce, stageChallenge: challenge, stageReceipt: staged.receipt, expected: expected, challenge: directChallenge, directEntry: true)
        let crtStaged = try SNESHakchiTemporaryGameDelivery.prepare(menu: menu, code: row.game.code, nonce: nonce, expected: expected,
            challenge: challenge, direct: .init(modules: modules, owner: owner, displayMode: "crt-filter"))
        let crtTransfer = try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner,
            nonce: nonce, stageChallenge: challenge, stageReceipt: crtStaged.receipt, expected: expected, challenge: directChallenge,
            directEntry: true, displayMode: "crt-filter")
        #expect(crtTransfer.plan.files["compat/display-" + nonce.uuidString + ".cfg"]?.bytes == display.overlay)
        #expect(crtTransfer.plan.files["compat/scanlines-" + nonce.uuidString + ".png"]?.bytes == display.scanlines)
        #expect(crtTransfer.body.range(of: display.overlay) != nil)
        let displayScanlines = try #require(display.scanlines)
        #expect(crtTransfer.body.range(of: displayScanlines) != nil)
        let crtProof = SNESHakchiTemporaryGameHandoff.DirectProof(modules: modules, owner: owner, challenge: directChallenge,
            receipt: crtTransfer.receipt, displayMode: "crt-filter")
        _ = try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: row.game.code, nonce: nonce,
            stageChallenge: challenge, stageReceipt: crtStaged.receipt, expected: expected, challenge: UUID(), direct: crtProof)
        let incorrectMode = SNESHakchiTemporaryGameHandoff.DirectProof(modules: modules, owner: owner, challenge: directChallenge,
            receipt: crtTransfer.receipt, displayMode: "pixel-perfect")
        #expect(throws: (any Error).self) {
            try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: row.game.code, nonce: nonce,
                stageChallenge: challenge, stageReceipt: crtStaged.receipt, expected: expected, challenge: UUID(), direct: incorrectMode)
        }
        #expect(directStage.plan.gameCode == game.code)
        let directReceipt = String(decoding: directStage.receipt, as: UTF8.self)
        #expect(directReceipt.contains("\nSOURCE_CODE=\(row.game.code)\n"))
        #expect(directReceipt.contains("\nSOURCE_ROM_SHA256=\(BackupManifest.digest(game.rom))\n"))
        #expect(directReceipt.contains("\nCODE=\(game.code)\n"))
        try directStage.requireReceipt(directStage.receipt)
        let wrongGame = directReceipt.replacingOccurrences(of: "SOURCE_CODE=\(row.game.code)", with: "SOURCE_CODE=CLV-U-00000")
        let wrongROM = directReceipt.replacingOccurrences(of: "SOURCE_ROM_SHA256=\(BackupManifest.digest(game.rom))", with: "SOURCE_ROM_SHA256=" + String(repeating: "0", count: 64))
        #expect(throws: (any Error).self) { try directStage.requireReceipt(Data(wrongGame.utf8)) }
        #expect(throws: (any Error).self) { try directStage.requireReceipt(Data(wrongROM.utf8)) }
        #expect(throws: (any Error).self) {
            try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner,
                nonce: nonce, stageChallenge: challenge, stageReceipt: legacyStage.receipt, expected: expected, challenge: directChallenge, directEntry: true)
        }
        let proof = SNESHakchiTemporaryGameHandoff.DirectProof(modules: modules, owner: owner, challenge: directChallenge, receipt: directStage.receipt)
        let wrongProof = SNESHakchiTemporaryGameHandoff.DirectProof(modules: modules, owner: owner, challenge: directChallenge, receipt: directStage.receipt + Data("wrong".utf8))
        #expect(throws: (any Error).self) {
            try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: row.game.code, nonce: nonce,
                stageChallenge: challenge, stageReceipt: staged.receipt, expected: expected, challenge: UUID(), direct: wrongProof)
        }
        let handoff = try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: row.game.code, nonce: nonce,
            stageChallenge: challenge, stageReceipt: staged.receipt, expected: expected, challenge: UUID(), direct: proof)
        #expect(!handoff.receipt.isEmpty)
        let menuSwitch = try SNESHakchiTemporaryMenuSwitch.prepare(menu: menu, code: row.game.code, nonce: nonce,
            stageChallenge: challenge, stageReceipt: staged.receipt, expected: expected, mcpPID: 123, daemonPID: 456, challenge: UUID(), direct: proof)
        #expect(!menuSwitch.receipt.isEmpty)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil))
    func bindsReviewedGameToPinnedPlayerAndSignalOwner() throws {
        let env = ProcessInfo.processInfo.environment
        let modules = try SNESHakchiModuleRelease.fromLocalArchive(URL(fileURLWithPath: try #require(env["HC_UPSTREAM_HMOD_ARCHIVE"])))
        let owner = try SNESHakchiTemporaryDirectLaunch.bundledOwner()
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1), row = initial.rows[0]
        let special = SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [special], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
            selected: [row.game.code], structure: .init(), order: .title)
        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.hakchiModuleMenu(artwork: art), nonce = UUID()
        let plan = try SNESHakchiTemporaryDirectLaunch.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner, nonce: nonce)
        #expect(plan.configuration.profile == plan.gameRoot + "/profile")
        #expect(plan.runRoot == "/run/swifthakchi")
        #expect(plan.moduleRoot == "/mnt/swifthakchi/hakchi-module")
        #expect(plan.files["compat/alien3.smc"]?.bytes == (try SNESHakchiTemporaryGame.prepare(menu: menu, code: row.game.code, nonce: nonce)).rom)
        #expect(plan.files["compat/retroarch.cfg"]?.bytes == plan.configuration.configuration)
        #expect(plan.files["compat/trial-menu-owner"]?.bytes == owner)
        #expect(plan.files["compat/retroarch"]?.executable == true)
        #expect(plan.files["compat/snes9x2010_libretro.so"]?.bytes.isEmpty == false)
        #expect(plan.configuration.controllerSHA256.count == 2)
        for name in ["clovercon1.cfg", "clovercon2.cfg"] {
            #expect(plan.moduleFiles["hakchi-module/libretro/joypad_autoconf/" + name]?.sha256 == plan.configuration.controllerSHA256[name])
        }
        #expect(throws: (any Error).self) {
            try SNESHakchiTemporaryDirectLaunch.prepare(menu: menu, code: row.game.code, modules: modules, owner: Data([0]), nonce: nonce)
        }
        #expect(throws: (any Error).self) {
            try SNESHakchiTemporaryDirectLaunch.prepare(menu: menu, code: "CLV-U-WRONG", modules: modules, owner: owner, nonce: nonce)
        }
    }

    @Test func rejectsUnapprovedOwnerBeforeUsingAnyModule() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1), row = initial.rows[0]
        let special = SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [special], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
            selected: [row.game.code], structure: .init(), order: .title)
        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.hakchiModuleMenu(artwork: art)
        #expect(throws: (any Error).self) {
            try SNESHakchiTemporaryDirectLaunch.prepare(menu: menu, code: row.game.code,
                modules: .init(frontend: Data(), core: Data()), owner: Data([0]), nonce: UUID())
        }
    }
}
