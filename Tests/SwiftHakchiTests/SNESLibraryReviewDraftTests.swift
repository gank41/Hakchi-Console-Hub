import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

@MainActor struct SNESLibraryReviewDraftTests {
    @Test func skippingUnavailableGamesKeepsOnlyPlayableCandidatesForTheSelectedPlayer() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 4)
        var rows = initial.rows
        for index in [1, 2, 3] {
            let row = rows[index]
            rows[index] = .init(game: row.game, source: row.source, prepared: nil, issue: "Requires review",
                                matches: [], evidence: .distinct,
                                preparationError: index == 2 ? .checksumNeedsReview : .unsupportedRegion)
        }
        let missingArt = rows[3].game
        try FileManager.default.removeItem(at: URL(fileURLWithPath: missingArt.romPath).appendingPathComponent(missingArt.code + ".png"))
        let review = SNESLibraryCompatibility(rows: rows, stockCodes: initial.stockCodes)
        let selected = Set(rows.map { $0.game.code })
        var draft = try SNESLibraryReviewDraft(review: review, originals: originals,
            cache: SNESLibraryObjectCache.prepare(review: review), selected: selected, structure: .init(), order: .title)
        let nativeExclusions = Set(rows.dropFirst().map { $0.game.code })
        #expect(draft.excludedCodes == nativeExclusions)
        draft.setAllowSkippingUnavailable(true)
        try draft.setHakchiPlayer(true)
        #expect(draft.excludedCodes == Set([rows[2].game.code, missingArt.code]))
        #expect(draft.effectiveImportCount == 2 && draft.selected == selected)

        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.hakchiModuleMenu(artwork: art, direct: true)
        let imports = menu.description.placements.filter { selected.contains($0.code) }
        #expect(Set(imports.map { $0.code }) == Set([rows[0].game.code, rows[1].game.code]))
        #expect(imports.first { $0.code == rows[1].game.code }?.kind == "compat")
        #expect(imports.first { $0.code == rows[0].game.code }?.kind == "import")
        try draft.setSelected(rows[1].game.code, selected: false)
        let nativeOnly = try draft.hakchiModuleMenu(artwork: art, direct: true)
        #expect(nativeOnly.description.placements.allSatisfy { $0.kind != "compat" })
        try draft.setSelected(rows[1].game.code, selected: true)
        try draft.setHakchiPlayer(false)
        #expect(draft.excludedCodes == nativeExclusions && draft.effectiveImportCount == 1)
        #expect(draft.selected == selected && draft.allowSkippingUnavailable)
    }

    @Test func hakchiModuleMenuKeepsCheatNamedGameBytesAndUsesInstalledCore() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root)
        var game = initial.rows[0].game
        let metadataURL = URL(fileURLWithPath: game.romPath).appendingPathComponent(game.code + ".desktop")
        let metadata = try String(contentsOf: metadataURL, encoding: .utf8).replacingOccurrences(of: "Imported 1", with: "Imported 1 [Cheat Code]")
        try Data(metadata.utf8).write(to: metadataURL)
        game = Game(code: game.code, desktopContent: metadata, consoleType: .snesUsa, source: .local)
        game.romPath = metadataURL.deletingLastPathComponent().path
        let first = try #require(SNESLibraryCompatibility.review(games: [game], originals: originals).rows.first)
        let special = SNESLibraryCompatibility.Row(game: first.game, source: first.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [special, initial.rows[1]], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals,
            cache: SNESLibraryObjectCache.prepare(review: review), selected: Set(review.rows.map { $0.game.code }),
            structure: .init(), order: .title)
        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let old = try draft.compatibilityMenuCandidate(sessions: [first.game.code: Data([7] + Array(repeating: 0, count: 15))], epoch: 4, artwork: art)
        let module = try draft.compatibilityMenuCandidate(sessions: [first.game.code: Data([7] + Array(repeating: 0, count: 15))], epoch: 4, artwork: art, useHakchiModule: true)
        let generated = try draft.hakchiModuleMenu(artwork: art)
        #expect(generated.description.version == 6)
        let moduleObjects = try draft.prepareCompatibilityObjects(sessions: [first.game.code: Data([7] + Array(repeating: 0, count: 15))], epoch: 4, includeCustomSupport: false)
        #expect(moduleObjects.supportPayload == nil && moduleObjects.frontendPackage == nil && moduleObjects.corePackage == nil)
        #expect(old.description.version == 3 && module.description.version == 5)
        #expect(module.objects == old.objects && module.sources == old.sources)
        let placement = try #require(module.description.placements.first { $0.code == first.game.code })
        let rom = try #require(placement.rom)
        let selectedRequest = try review.prepareCompatibilityLaunch(code: first.game.code, selected: [first.game.code], decisions: [:],
            session: Data([7] + Array(repeating: 0, count: 15)), epoch: 4)
        #expect(rom == selectedRequest.source.sha256 + ".sfc")
        let syncPlacement = try #require(generated.description.placements.first { $0.code == first.game.code })
        let syncROM = try #require(syncPlacement.rom)
        let syncDesktop = String(format: "pages/%03d/%@/%@.desktop", syncPlacement.page, first.game.code, first.game.code)
        #expect(syncROM == rom)
        #expect(try SNESOneGameMenu.fields(#require(generated.files[syncDesktop]))["exec"] == "/mnt/swifthakchi/hakchi-module/bin/snes9x2010 \(SNESLibraryMenu.namespace)/objects/\(syncROM)")
        let directModule = try draft.hakchiModuleMenu(artwork: art, direct: true)
        let moduleBytes = try #require(directModule.files[syncDesktop])
        let directFields = try SNESOneGameMenu.fields(moduleBytes)
        #expect(directModule.usesDirectModulePlayer && !generated.usesDirectModulePlayer)
        #expect(directFields["exec"] == SNESDirectModuleLauncher.path + " " + first.game.code + " " + SNESLibraryMenu.namespace + "/objects/" + syncROM)
        #expect(directFields["savecount"] == "0" && directModule.objects == generated.objects)
        if let fixturePath = ProcessInfo.processInfo.environment["HC_SYNC_BINDING_FIXTURE"] {
            let fixture = URL(fileURLWithPath: fixturePath, isDirectory: true)
            try selectedRequest.frame.write(to: fixture.appendingPathComponent("frame"))
            try Data(syncROM.utf8).write(to: fixture.appendingPathComponent("rom-name"))
            try #require(generated.objects[syncROM]).write(to: fixture.appendingPathComponent("rom"))
            try moduleBytes.write(to: fixture.appendingPathComponent("module.desktop"))
            let directMenu = try old.withNativeArtwork()
            let directPlacement = try #require(directMenu.description.placements.first { $0.code == first.game.code })
            let directDesktop = String(format: "pages/%03d/%@/%@.desktop", directPlacement.page, first.game.code, first.game.code)
            let directBytes = try #require(directMenu.files[directDesktop])
            let directFields = try SNESOneGameMenu.fields(directBytes)
            let directEntry = try #require(directFields["exec"])
            try Data(directEntry.utf8).write(to: fixture.appendingPathComponent("direct-entry"))
        }
        let path = String(format: "pages/%03d/%@/%@.desktop", placement.page, first.game.code, first.game.code)
        #expect(try SNESOneGameMenu.fields(#require(module.files[path]))["exec"] == "/mnt/swifthakchi/hakchi-module/bin/snes9x2010 \(SNESLibraryMenu.namespace)/objects/\(rom)")
        #expect(try SNESOneGameMenu.fields(#require(module.files[path]))["name"] == "Imported 1 [Cheat Code]")
        let renderedModule = try module.withNativeArtwork()
        #expect(renderedModule.description.version == 6)
        #expect(generated.objects == renderedModule.objects)
        let temporary = try SNESHakchiTemporaryGame.prepare(menu: renderedModule, code: first.game.code, nonce: UUID())
        let temporaryFields = try SNESOneGameMenu.fields(temporary.desktop)
        #expect(temporaryFields["exec"] == temporary.root + "/launch")
        #expect(temporaryFields["path"] == temporary.root + "/profile")
        #expect(temporaryFields["icon"] == temporary.root + "/menu/" + temporary.code + "/" + temporary.code + ".png")
        #expect(temporaryFields["code"] == temporary.code && temporary.code != first.game.code)
        #expect(temporaryFields["name"] == "Imported 1 [Cheat Code]")
        #expect(temporary.rom == renderedModule.objects[rom])
        let fake = root.appendingPathComponent("fake-player"), arguments = root.appendingPathComponent("player-args")
        try Data("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$HC_CAPTURE\"\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let launcherScript = String(decoding: temporary.launcher, as: UTF8.self).replacingOccurrences(of: "/mnt/swifthakchi/hakchi-module/bin/snes9x2010", with: fake.path)
        let launcherProcess = Process(); launcherProcess.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcherProcess.arguments = ["-c", launcherScript, "trial", "--save-data-backing-file", "/var/lib/existing-save", "--save-on-quit", "/var/lib/existing-state"]
        var env = ProcessInfo.processInfo.environment; env["HC_CAPTURE"] = arguments.path; launcherProcess.environment = env
        try launcherProcess.run(); launcherProcess.waitUntilExit(); #expect(launcherProcess.terminationStatus == 0)
        let captured = try String(contentsOf: arguments, encoding: .utf8).components(separatedBy: "\n")
        let backing = try #require(captured.lastIndex(of: "--save-data-backing-file"))
        let state = try #require(captured.lastIndex(of: "--save-on-quit"))
        #expect(captured[backing + 1] == temporary.root + "/profile/cartridge.sram")
        #expect(captured[state + 1] == temporary.root + "/profile/output/savestate")
        for (option, path) in [
            ("--rollback-input-dir", "/profile/input"), ("--rollback-output-dir", "/profile/output"),
            ("--load-state-file", "/profile/input/savestate"), ("--save-screenshot-on-quit", "/profile/screenshot.png"),
            ("--load-time-path", "/profile/input/time.txt"), ("--save-time-path", "/profile/output/time.txt")
        ] {
            let index = try #require(captured.lastIndex(of: option))
            #expect(captured[index + 1] == temporary.root + path)
        }
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryGame.prepare(menu: renderedModule, code: "CLV-U-NONE1", nonce: UUID()) }
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryGame.prepare(menu: renderedModule, code: initial.rows[1].game.code, nonce: UUID()) }
        let activeNonce = UUID(), activeSource = SNESLibraryInventoryTests()
        let activeFrame = try activeSource.frame(challenge: activeNonce, menu: renderedModule)
        let active = try activeSource.parse(activeFrame, challenge: activeNonce)
        #expect(active.selection.id == renderedModule.id && active.capacity.objects[rom] != nil)
        let inventorySource = SNESLibraryInventoryTests(), nonce = UUID()
        let inventory = try inventorySource.parse(inventorySource.frame(challenge: nonce), challenge: nonce)
        #expect(throws: (any Error).self) {
            try SNESLibraryCopyCommands.prepare(menu: renderedModule, before: inventory, runtimeSHA256: String(repeating: "b", count: 64), challenge: UUID())
        }
        let staged = try SNESLibraryCopyCommands.prepareCompatibilityCandidate(menu: renderedModule, before: inventory, runtimeSHA256: String(repeating: "b", count: 64), challenge: UUID())
        let wire = try SNESLibraryStartupScripts.compatibilityCandidateManifest(for: renderedModule)
        #expect(staged.wireSHA256 == BackupManifest.digest(wire))
        let romBytes = try #require(renderedModule.objects[rom])
        #expect(staged.body.range(of: wire) != nil && staged.body.range(of: romBytes) != nil)
        #expect(staged.script.contains("SELECTOR_CHANGED=0"))
        let data = root.appendingPathComponent("console-data"), runtime = root.appendingPathComponent("runtime")
        for directory in [data, runtime, data.appendingPathComponent("clover")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let settings = data.appendingPathComponent("clover/settings.json"), sentinel = Data("existing console data".utf8)
        try sentinel.write(to: settings)
        let pin = try SNESLibraryCopyCommandsTests().makeRuntime(root: root, data: data, runtime: runtime, fault: "valid")
        let script = staged.script.replacingOccurrences(of: "stat -L -c '%s' \"/proc/$$/fd/7\"", with: "stat -c '%s' \"$stage/.upload\"")
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path)
            .replacingOccurrences(of: "/var/lib", with: data.path).replacingOccurrences(of: "/etc/clover", with: root.path)
            .replacingOccurrences(of: "/proc/mounts", with: root.appendingPathComponent("mounts").path)
            .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: pin)
            .replacingOccurrences(of: String(repeating: "b", count: 64), with: BackupManifest.digest(try Data(contentsOf: runtime.appendingPathComponent("runtime-files.sha256"))))
        let command = root.appendingPathComponent("copy-module-candidate.sh"), input = root.appendingPathComponent("copy-module-candidate.bin")
        try Data(script.utf8).write(to: command); try staged.body.write(to: input)
        let process = Process(), stdin = try FileHandle(forReadingFrom: input), stderr = Pipe()
        defer { try? stdin.close() }
        process.executableURL = URL(fileURLWithPath: "/bin/sh"); process.arguments = [command.path]
        process.standardInput = stdin; process.standardOutput = FileHandle.nullDevice; process.standardError = stderr
        try process.run()
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: deadline)
        defer { deadline.cancel() }
        process.waitUntilExit()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        #expect(process.terminationStatus == 0, "\(String(decoding: errors, as: UTF8.self))")
        let namespace = data.appendingPathComponent("swifthakchi/snes-v2")
        #expect(try Data(contentsOf: namespace.appendingPathComponent("objects/" + rom)) == romBytes)
        #expect(try Data(contentsOf: namespace.appendingPathComponent("menus/" + renderedModule.id.uuidString + "/menu.manifest")) == wire)
        #expect(try Data(contentsOf: settings) == sentinel)
        #expect(!FileManager.default.fileExists(atPath: namespace.appendingPathComponent("active-menu").path))
        let convertedAfterArtwork = try old.withNativeArtwork().withHakchiModuleLauncher()
        let convertedBeforeArtwork = try old.withHakchiModuleLauncher().withNativeArtwork()
        #expect(convertedAfterArtwork.manifest == convertedBeforeArtwork.manifest)
        #expect(convertedAfterArtwork.files == convertedBeforeArtwork.files && convertedAfterArtwork.objects == convertedBeforeArtwork.objects)
        #expect(throws: (any Error).self) { try SNESLibraryMaterial.freeze(menu: module, in: root) }
        let candidate = try SNESLibraryMaterial.freezeCompatibilityCandidate(menu: module, in: root)
        #expect(try SNESLibraryMaterial.loadCompatibilityCandidate(directory: candidate.directory, expectedReviewSHA256: candidate.reviewSHA256).menu.manifest == module.manifest)
    }
    @Test(arguments: ["region", "cartridge"]) func compatibilityReviewChoiceKeepsSelectionAndCanBeReversed(_ kind: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1)
        let game = initial.rows[0].game
        let path = URL(fileURLWithPath: game.romPath).appendingPathComponent(game.code + ".sfc")
        var source = try Data(contentsOf: path); let h = 0x7fc0
        if kind == "region" { source[h+0x19] = 2 }
        else { source[h+0x16] = 5; source[h+0x18] = 3 }
        source[h+0x1c] = 255; source[h+0x1d] = 255; source[h+0x1e] = 0; source[h+0x1f] = 0
        let sum = source.reduce(0) { $0 + Int($1) } & 0xffff
        source[h+0x1c] = UInt8((sum ^ 0xffff) & 255); source[h+0x1d] = UInt8((sum ^ 0xffff) >> 8)
        source[h+0x1e] = UInt8(sum & 255); source[h+0x1f] = UInt8(sum >> 8)
        try source.write(to: path)
        let review = try SNESLibraryCompatibility.review(games: [game], originals: originals)
        var draft = try SNESLibraryReviewDraft(review: review, originals: originals,
            cache: SNESLibraryObjectCache.prepare(review: review), selected: [game.code], structure: .init(), order: .title)
        #expect(draft.excludedCodes == [game.code])
        #expect(throws: (any Error).self) { try draft.menu() }
        try draft.setTryCompatibilityReviewGames(true)
        #expect(draft.selected == [game.code] && draft.excludedCodes.isEmpty)
        let menu = try draft.menu()
        #expect(menu.description.placements.contains { $0.code == game.code })
        let material = try SNESLibraryMaterial.freeze(menu: menu, in: root)
        try material.validate()
        #expect(try Data(contentsOf: path) == source)
        try draft.setTryCompatibilityReviewGames(false)
        #expect(draft.excludedCodes == [game.code] && draft.selected == [game.code])
        source[0] ^= 1; try source.write(to: path)
        #expect(throws: (any Error).self) { try draft.setTryCompatibilityReviewGames(true) }
        #expect(!draft.tryCompatibilityReviewGames)
    }
    @Test func compatibilityReviewRechecksDuplicateChoicesWhenEvidenceChanges() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1)
        var game = initial.rows[0].game
        let directory = URL(fileURLWithPath: game.romPath), metadataPath = directory.appendingPathComponent(game.code + ".desktop")
        let metadata = try String(contentsOf: metadataPath, encoding: .utf8).replacingOccurrences(of: "Imported 1", with: "Été")
        try Data(metadata.utf8).write(to: metadataPath)
        game = Game(code: game.code, desktopContent: metadata, consoleType: .snesUsa, source: .local); game.romPath = directory.path
        let path = directory.appendingPathComponent(game.code + ".sfc")
        var rom = try Data(contentsOf: path); let h = 0x7fc0
        rom[h+0x19] = 2; rom[h+0x1c] = 255; rom[h+0x1d] = 255; rom[h+0x1e] = 0; rom[h+0x1f] = 0
        let sum = rom.reduce(0) { $0 + Int($1) } & 0xffff
        rom[h+0x1c] = UInt8((sum ^ 0xffff) & 255); rom[h+0x1d] = UInt8((sum ^ 0xffff) >> 8)
        rom[h+0x1e] = UInt8(sum & 255); rom[h+0x1f] = UInt8(sum >> 8); try rom.write(to: path)
        let review = try SNESLibraryCompatibility.review(games: [game], originals: originals,
            stockPayloadSHA256: ["CLV-P-AAAAA": BackupManifest.digest(rom)])
        var draft = try SNESLibraryReviewDraft(review: review, originals: originals,
            cache: SNESLibraryObjectCache.prepare(review: review), selected: [game.code], structure: .init(), order: .title)
        #expect(review.rows[0].matches.count == 2)
        try draft.setDecision(game.code, resolution: .keepImported)
        try draft.setTryCompatibilityReviewGames(true)
        #expect(draft.review.rows[0].matches == ["CLV-P-AAAAA"])
        #expect(draft.decisions[game.code] == nil)
        #expect(try !draft.menu().description.placements.contains { $0.code == game.code })
    }
    @Test(arguments: ["unsupported-rom", "missing-art"])
    func unavailableGamesStaySelectedUntilTheUserExplicitlyChoosesToSkipThem(_ fault: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root)
        let bad = initial.rows[1].game, folder = URL(fileURLWithPath: bad.romPath)
        if fault == "unsupported-rom" { try Data("not a ROM".utf8).write(to: folder.appendingPathComponent(bad.code + ".sfc")) }
        else { try FileManager.default.removeItem(at: folder.appendingPathComponent(bad.code + ".png")) }
        let review = try SNESLibraryCompatibility.review(games: initial.rows.map(\.game), originals: originals)
        let cache = try SNESLibraryObjectCache.prepare(review: review), selected = Set(review.rows.map { $0.game.code })
        var draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: cache, selected: selected,
            structure: .init(mode: .stockRootPagesEqual), order: .title)
        #expect(draft.unavailableCodes == [bad.code] && draft.selected == selected)
        #expect(draft.effectiveImportCount == 1)
        #expect(throws: (any Error).self) { try draft.menu() }
        draft.setAllowSkippingUnavailable(true)
        let menu = try draft.menu()
        #expect(draft.selected == selected && draft.effectiveImportCount == 1)
        #expect(menu.description.placements.filter { $0.kind == "import" }.count == 1)
        #expect(!menu.description.placements.contains { $0.code == bad.code })
    }
    @Test func changedSelectionsAndStructureInvalidateTheDraftWithoutReimportingFiles() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (review, originals) = try SNESLibraryMaterialTests().fixture(root), cache = try SNESLibraryObjectCache.prepare(review: review)
        let selected = Set(review.rows.map { $0.game.code })
        var draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: cache, selected: selected,
            structure: .init(mode: .stockRootPagesEqual), order: .title)
        let old = draft.fingerprint, code = review.rows[0].game.code
        try draft.setSelected(code, selected: false)
        #expect(draft.fingerprint != old && draft.selected.count == 1)
        let next = draft.fingerprint
        draft.setStructure(.init(mode: .stockRootFoldersEqual))
        #expect(draft.fingerprint != next)
        #expect(try draft.menu().description.structure.mode == .stockRootFoldersEqual)
        #expect(throws: (any Error).self) { try draft.setSelected("foreign", selected: true) }
        #expect(draft.selected.count == 1)
    }
    @Test func changedCachedSourcesRequireARefreshBeforePreparingConsoleMaterial() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (review, originals) = try SNESLibraryMaterialTests().fixture(root), cache = try SNESLibraryObjectCache.prepare(review: review)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: cache, selected: Set(review.rows.map { $0.game.code }),
            structure: .init(), order: .title)
        _ = try draft.menu()
        let game = review.rows[0].game, file = URL(fileURLWithPath: game.romPath).appendingPathComponent(game.code + ".sfc"), data = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file); try data.write(to: file)
        #expect(throws: (any Error).self) { try draft.menu() }
        #expect(draft.selected.count == 2)
    }
    @Test(arguments: [false, true]) func uncertainBuiltInMatchesNeedAChoiceAndKeepOnlyOneVersion(_ unavailable: Bool) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1)
        let stock = try #require(originals.entries.first), desktop = try #require(stock.files.first { $0.name.hasSuffix(".desktop") })
        let title = try #require(SNESOneGameMenu.fields(desktop.data)["name"])
        var game = initial.rows[0].game
        let path = URL(fileURLWithPath: game.romPath).appendingPathComponent(game.code + ".desktop")
        let updated = try String(contentsOf: path, encoding: .utf8).replacingOccurrences(of: "Name=Imported 1", with: "Name=" + title)
        try Data(updated.utf8).write(to: path); game = Game(code: game.code, desktopContent: updated, consoleType: .snesUsa, source: .local); game.romPath = path.deletingLastPathComponent().path
        if unavailable { try Data("not a ROM".utf8).write(to: path.deletingLastPathComponent().appendingPathComponent(game.code + ".sfc")) }
        let review = try SNESLibraryCompatibility.review(games: [game], originals: originals), cache = try SNESLibraryObjectCache.prepare(review: review)
        var draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: cache, selected: [game.code], structure: .init(), order: .title)
        #expect(draft.unresolvedDuplicateCodes == [game.code])
        #expect(throws: (any Error).self) { try draft.menu() }
        if unavailable { draft.setAllowSkippingUnavailable(true) }
        else { try draft.setDecision(game.code, resolution: .keepBuiltIn) }
        let menu = try draft.menu()
        #expect(draft.unresolvedDuplicateCodes.isEmpty && !menu.description.placements.contains { $0.code == game.code })
        #expect(menu.description.stock.count == originals.entries.count)
        #expect(draft.effectiveImportCount == 0 && draft.selected == [game.code])

    }
    @Test func irregularNativeCandidateEntersTheNormalMenuWithoutChangingItsSource() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1)
        let game = initial.rows[0].game
        var rom = oneGameSyntheticROM(byteCount: 2*1024*1024)
        rom.removeLast(512*1024)
        let path = URL(fileURLWithPath: game.romPath).appendingPathComponent(game.code + ".sfc")
        try rom.write(to: path)
        let review = try SNESLibraryCompatibility.review(games: [game], originals: originals)
        let cache = try SNESLibraryObjectCache.prepare(review: review)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: cache,
            selected: [game.code], structure: .init(mode: .stockRootPagesEqual), order: .title)
        #expect(review.rows[0].readiness == .ready && draft.effectiveImportCount == 1)
        let menu = try draft.menu()
        #expect(menu.description.placements.filter { $0.kind == "import" }.map(\.code) == [game.code])
        #expect(try Data(contentsOf: path) == rom && game.isSelected)
    }
    @Test func compatibilityRequestUsesCurrentDraftSelectionAndDuplicateChoice() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1)
        let original = try #require(originals.entries.first), game = initial.rows[0].game
        let source = try #require(initial.rows[0].source)
        let row = SNESLibraryCompatibility.Row(game: game, source: source, prepared: nil,
            issue: "Needs support", matches: [original.code], evidence: .possible, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [row], stockCodes: Set(originals.entries.map(\.code)))
        let cache = try SNESLibraryObjectCache.prepare(review: review)
        var draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: cache,
            selected: [game.code], structure: .init(), order: .title)
        let token = Data([7] + Array(repeating: 0, count: 15))
        #expect(throws: (any Error).self) { try draft.prepareCompatibilityLaunch(code: game.code, session: token, epoch: 4) }
        #expect(throws: (any Error).self) { try draft.compatibilityLayoutPreview() }
        try draft.setDecision(game.code, resolution: .keepImported)
        let result = try draft.prepareCompatibilityLaunch(code: game.code, session: token, epoch: 4)
        #expect(result.frame.count == 107)
        let batch = try draft.prepareCompatibilityLaunches(sessions: [game.code: token], epoch: 4)
        #expect(batch[game.code]?.frame == result.frame)
        let replacement = try draft.compatibilityMenuPreview(sessions: [game.code: token], epoch: 4)
        #expect(replacement.resolvedCodes.contains(game.code) && !replacement.resolvedCodes.contains(original.code))
        #expect(Set(try draft.compatibilityLayoutPreview().screens.flatMap(\.gameCodes)) == replacement.resolvedCodes)
        #expect(throws: (any Error).self) { try draft.menu() } // Local review does not enable console sync.
        draft.setAllowSkippingUnavailable(true)
        #expect(try draft.prepareCompatibilityLaunches(sessions: [:], epoch: 4).isEmpty)
        #expect(throws: (any Error).self) { try draft.compatibilityLayoutPreview() }
        draft.setAllowSkippingUnavailable(false)
        try draft.setSelected(game.code, selected: false)
        let emptyContent = try draft.prepareCompatibilityObjects(sessions: [:], epoch: 4)
        #expect(emptyContent.controllerProfile == nil && emptyContent.corePackage == nil && emptyContent.frontendPackage == nil && emptyContent.supportPayload == nil && emptyContent.items.isEmpty && emptyContent.objects.isEmpty)
        #expect(throws: (any Error).self) { try draft.prepareCompatibilityLaunch(code: game.code, session: token, epoch: 4) }
        #expect(throws: (any Error).self) { try draft.prepareCompatibilityLaunches(sessions: [game.code: token], epoch: 4) }
        #expect(try draft.prepareCompatibilityLaunches(sessions: [:], epoch: 4).isEmpty)
        try draft.setSelected(game.code, selected: true)
        try draft.setDecision(game.code, resolution: .keepBuiltIn)
        let builtIn = try draft.compatibilityMenuPreview(sessions: [:], epoch: 4)
        #expect(!builtIn.resolvedCodes.contains(game.code) && builtIn.resolvedCodes.contains(original.code) && builtIn.requests.isEmpty)
    }
    @Test func compatibilitySelectionPreparesOnlyItsOwnBackupReferences() async throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1)
        let candidate = try #require(initial.rows.first), game = candidate.game
        let unsupported = SNESLibraryCompatibility.Row(game: game, source: candidate.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [unsupported], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
                                               selected: [game.code], structure: .init(), order: .title)
        let f = SNESLibraryInventoryTests(), nonce = UUID(), inventory = try f.parse(f.frame(challenge: nonce), challenge: nonce)
        let backup = try await SNESLibraryBackup.capture(inventory: inventory, root: root, read: { _, _ in Data("{}".utf8) }, refresh: { inventory })
        let token = Data([7] + Array(repeating: 0, count: 15))
        let refs = try draft.prepareCompatibilityRecoveryReferences(backup: backup, current: inventory, root: root, sessions: [game.code: token], epoch: 4)
        let reference = try #require(refs[game.code])
        #expect(Set(refs.keys) == [game.code] && reference.evidence.original == .absent)
        #expect(reference.evidence.romSHA256 == candidate.source?.sha256)
        #expect(throws: (any Error).self) { try draft.prepareCompatibilityRecoveryReferences(backup: backup, current: inventory, root: root, sessions: [game.code: token], epoch: 4) }
        #expect(throws: (any Error).self) { try draft.prepareCompatibilityRecoveryReferences(backup: backup, current: inventory, root: root, sessions: [:], epoch: 4) }
        #expect(throws: (any Error).self) { try draft.menu() } // Preparation is still not permission to sync.
    }
    @Test func compatibilityReferenceBatchPreflightsAllNamesBeforeCreatingAny() async throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 2)
        let rows = initial.rows.map { SNESLibraryCompatibility.Row(game: $0.game, source: $0.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge) }
        let review = SNESLibraryCompatibility(rows: rows, stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
                                               selected: Set(rows.map { $0.game.code }), structure: .init(), order: .title)
        let f = SNESLibraryInventoryTests(), nonce = UUID(), inventory = try f.parse(f.frame(challenge: nonce), challenge: nonce)
        let backup = try await SNESLibraryBackup.capture(inventory: inventory, root: root, read: { _, _ in Data("{}".utf8) }, refresh: { inventory })
        let tokens = [rows[0].game.code: Data([1] + Array(repeating: 0, count: 15)), rows[1].game.code: Data([2] + Array(repeating: 0, count: 15))]
        let blocker = root.appendingPathComponent("SNES-Compatibility-02" + String(repeating: "00", count: 15) + "-4")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: false)
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        #expect(throws: (any Error).self) { try draft.prepareCompatibilityRecoveryReferences(backup: backup, current: inventory, root: root, sessions: tokens, epoch: 4) }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: blocker.path).isEmpty)
        try FileManager.default.removeItem(at: blocker)
        let duplicateToken = Data([1] + Array(repeating: 0, count: 15))
        #expect(throws: (any Error).self) { try draft.prepareCompatibilityRecoveryReferences(backup: backup, current: inventory, root: root, sessions: [rows[0].game.code: duplicateToken, rows[1].game.code: duplicateToken], epoch: 4) }
        let references = try draft.prepareCompatibilityRecoveryReferences(backup: backup, current: inventory, root: root, sessions: tokens, epoch: 4)
        #expect(Set(references.keys) == Set(rows.map { $0.game.code }))
        #expect(Set(references.values.map { $0.directory.lastPathComponent }).count == 2)
    }
    @Test func returningToOriginalGamesNeedsNoROMCopiesAndKeepsAllBuiltIns() throws {
        let originals = try SNESLibraryCompatibilityTests().originals(), menu = try SNESLibraryMenu.originalGames(originals: originals)
        #expect(menu.objects.isEmpty && menu.sources.isEmpty && menu.graph.screens.count == 1)
        #expect(menu.description.stock.count == originals.entries.count && menu.description.placements.allSatisfy { $0.kind == "stock" })
        try menu.validate(); try SNESLibraryRestore.validateStock(menu, originals: originals)
    }
    @Test func compatibilityPreviewUsesTheActualFolderPlannerAndRespectsSkipChoice() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root)
        let first = initial.rows[0]
        let unsupported = SNESLibraryCompatibility.Row(game: first.game, source: first.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [unsupported, initial.rows[1]], stockCodes: initial.stockCodes)
        let cache = try SNESLibraryObjectCache.prepare(review: review), selected = Set(review.rows.map { $0.game.code })
        var draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: cache, selected: selected,
            structure: .init(mode: .stockRootPagesEqual, maximumGamesPerPage: .thirtyFive), order: .title)
        let token = Data([7] + Array(repeating: 0, count: 15))
        let preview = try draft.compatibilityMenuPreview(sessions: [first.game.code: token], epoch: 4)
        let visible = try draft.compatibilityLayoutPreview()
        #expect(Set(visible.screens.flatMap(\.gameCodes)) == preview.resolvedCodes)
        #expect(preview.resolvedCodes == initial.stockCodes.union(selected))
        #expect(Set(preview.graph.screens.flatMap(\.gameCodes)) == preview.resolvedCodes)
        #expect(Set(preview.requests.keys) == [first.game.code])
        #expect(Set(preview.graph.screens[0].gameCodes) == initial.stockCodes)
        #expect(throws: (any Error).self) { try draft.menu() }
        draft.setAllowSkippingUnavailable(true)
        let skipped = try draft.compatibilityMenuPreview(sessions: [:], epoch: 4)
        #expect(skipped.requests.isEmpty && !skipped.resolvedCodes.contains(first.game.code))
        #expect(skipped.resolvedCodes.contains(initial.rows[1].game.code))
    }
    @Test func compatibilityMenuContentPreservesROMAndArtworkWithoutEnablingSync() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1)
        let old = initial.rows[0]
        let candidate = SNESLibraryCompatibility.Row(game: old.game, source: old.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [candidate], stockCodes: initial.stockCodes)
        let cache = try SNESLibraryObjectCache.prepare(review: review)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: cache,
            selected: [candidate.game.code], structure: .init(), order: .title)
        let token = Data([7] + Array(repeating: 0, count: 15))
        let content = try draft.prepareCompatibilityObjects(sessions: [candidate.game.code: token], epoch: 4)
        let item = try #require(content.items[candidate.game.code])
        let source = URL(fileURLWithPath: candidate.game.romPath).appendingPathComponent(candidate.game.code + ".sfc")
        #expect(item.rom.hasSuffix(".sfc"))
        #expect(content.objects[item.rom] == (try Data(contentsOf: source)))
        #expect(content.objects[item.artwork] != nil && content.objects[item.smallArtwork] != nil)
        #expect(throws: (any Error).self) { try draft.menu() }
        let metadata = source.deletingLastPathComponent().appendingPathComponent(candidate.game.code + ".desktop")
        let oldMetadata = try Data(contentsOf: metadata)
        try Data("[Desktop Entry]\nName=Changed\n".utf8).write(to: metadata)
        #expect(throws: (any Error).self) { try draft.prepareCompatibilityObjects(sessions: [candidate.game.code: token], epoch: 4) }
        try oldMetadata.write(to: metadata)
        let artwork = source.deletingLastPathComponent().appendingPathComponent(candidate.game.code + ".png")
        let oldArtwork = try Data(contentsOf: artwork), outside = root.appendingPathComponent("outside.png")
        try oldArtwork.write(to: outside); try FileManager.default.removeItem(at: artwork)
        try FileManager.default.createSymbolicLink(at: artwork, withDestinationURL: outside)
        #expect(throws: (any Error).self) { try draft.prepareCompatibilityObjects(sessions: [candidate.game.code: token], epoch: 4) }
        try FileManager.default.removeItem(at: artwork); try oldArtwork.write(to: artwork)
        try Data([1,2,3]).write(to: source)
        #expect(throws: (any Error).self) { try draft.prepareCompatibilityObjects(sessions: [candidate.game.code: token], epoch: 4) }
    }
    @Test func compatibilityMenuContentSharesIdenticalObjectsAcrossGames() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root)
        let rows = initial.rows.map { row in
            SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
                issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        }
        let review = SNESLibraryCompatibility(rows: rows, stockCodes: initial.stockCodes)
        let cache = try SNESLibraryObjectCache.prepare(review: review), selected = Set(rows.map { $0.game.code })
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: cache,
            selected: selected, structure: .init(), order: .title)
        let sessions = [rows[0].game.code: Data([1] + Array(repeating: 0, count: 15)), rows[1].game.code: Data([2] + Array(repeating: 0, count: 15))]
        let content = try draft.prepareCompatibilityObjects(sessions: sessions, epoch: 4)
        #expect(content.items.count == 2 && content.objects.count == 3 && content.sources.count == 6)
        #expect(content.items[rows[0].game.code]?.rom == content.items[rows[1].game.code]?.rom)
    }
    @Test func mixedCompatibilityMenuCandidateIsVersionedAndCannotBeTransferred() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (firstReview, originals) = try SNESLibraryMaterialTests().fixture(root)
        var initial = firstReview
        if let gamePath = ProcessInfo.processInfo.environment["HC_COMPAT_MENU_SOURCE_GAME"],
           let romPath = ProcessInfo.processInfo.environment["HC_COMPAT_MENU_SOURCE_ROM"] {
            let source = URL(fileURLWithPath: gamePath, isDirectory: true)
            let code = source.lastPathComponent
            let directory = root.appendingPathComponent(code, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let rom = URL(fileURLWithPath: romPath)
            guard rom.deletingLastPathComponent().standardizedFileURL == source.standardizedFileURL else { throw SNESLibraryMenu.failure() }
            for name in [code + ".desktop", code + ".png", rom.lastPathComponent] {
                try Data(contentsOf: source.appendingPathComponent(name)).write(to: directory.appendingPathComponent(name))
            }
            let desktop = try String(contentsOf: directory.appendingPathComponent(code + ".desktop"), encoding: .utf8)
            var game = Game(code: code, desktopContent: desktop, consoleType: .snesUsa, source: .local)
            game.romPath = directory.path
            let actual = try SNESLibraryCompatibility.review(games: [game], originals: originals)
            #expect(actual.rows.first?.readiness == .appSupportNeeded)
            initial = SNESLibraryCompatibility(rows: [try #require(actual.rows.first), firstReview.rows[1]], stockCodes: firstReview.stockCodes)
        } else if let path = ProcessInfo.processInfo.environment["HC_COMPAT_MENU_SOURCE_ROM"] {
            let first = try #require(initial.rows.first)
            let source = URL(fileURLWithPath: path), ext = source.pathExtension.lowercased()
            guard ["sfc", "smc"].contains(ext) else { throw SNESLibraryMenu.failure() }
            let directory = URL(fileURLWithPath: first.game.romPath)
            let synthetic = directory.appendingPathComponent(first.game.code + ".sfc")
            if ext != "sfc" { try FileManager.default.removeItem(at: synthetic) }
            try Data(contentsOf: source).write(to: directory.appendingPathComponent(first.game.code + "." + ext))
            initial = try SNESLibraryCompatibility.review(games: initial.rows.map(\.game), originals: originals)
        }
        let first = initial.rows[0]
        let compatibility = ProcessInfo.processInfo.environment["HC_COMPAT_MENU_SOURCE_GAME"] == nil
            ? SNESLibraryCompatibility.Row(game: first.game, source: first.source, prepared: nil,
                issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
            : first
        let review = SNESLibraryCompatibility(rows: [compatibility, initial.rows[1]], stockCodes: initial.stockCodes)
        let cache = try SNESLibraryObjectCache.prepare(review: review)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: cache,
            selected: Set(review.rows.map { $0.game.code }), structure: .init(mode: .stockRootPagesEqual), order: .title)
        let token = Data([7] + Array(repeating: 0, count: 15))
        if let fixture = ProcessInfo.processInfo.environment["HC_COMPAT_MENU_REQUEST_FIXTURE"] {
            let request = try draft.prepareCompatibilityLaunch(code: first.game.code, session: token, epoch: 4)
            try request.frame.write(to: URL(fileURLWithPath: fixture), options: .atomic)
        }
        let material = try draft.prepareCompatibilityObjects(sessions: [first.game.code: token], epoch: 4)
        let controller = try #require(material.controllerProfile)
        #expect(controller.name == "clovercon.cfg")
        let expectedController = try SNESCompatibilityControllerProfile.load()
        #expect(controller.bytes == expectedController)
        #expect(material.objects[controller.name] == nil)
        let support = try #require(material.supportPayload)
        #expect(support.files.map(\.relativePath) == ["autoconfig/clovercon.cfg", "retroarch", "snes9x2010_libretro.so", "size-probe"])
        #expect(support.totalBytes == 1_459 + 2_657_408 + 3_385_720 + 5_428)
        #expect(support.files.allSatisfy { $0.sha256 == BackupManifest.digest($0.bytes) })
        #expect(support.runtimeRoot == "/mnt/swifthakchi/snes-compat")
        let frontend = try #require(material.frontendPackage)
        #expect(frontend.frontend.count == 2_657_408)
        #expect(material.objects["retroarch"] == nil)
        let bundledCore = try #require(material.corePackage)
        #expect(bundledCore.core.count == 3_385_720)
        #expect(material.objects["snes9x2010_libretro.so"] == nil)
        let wrongName = SNESCompatibilityControllerProfile.Prepared(name: "other.cfg", bytes: controller.bytes)
        #expect(throws: (any Error).self) { try SNESCompatibilitySupportPayload(controller: wrongName, core: bundledCore, frontend: frontend) }
        let wrongBytes = SNESCompatibilityControllerProfile.Prepared(name: controller.name, bytes: controller.bytes + Data([0]))
        #expect(throws: (any Error).self) { try SNESCompatibilitySupportPayload(controller: wrongBytes, core: bundledCore, frontend: frontend) }
        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let candidate = try draft.compatibilityMenuCandidate(sessions: [first.game.code: token], epoch: 4, artwork: art)
        #expect(candidate.description.version == 3)
        let sourceName = try #require(first.source?.filename)
        #expect(candidate.description.placements.contains { $0.code == first.game.code && $0.kind == "compat" && $0.rom?.hasSuffix("." + URL(fileURLWithPath: sourceName).pathExtension.lowercased()) == true })
        #expect(candidate.description.placements.contains { $0.code == initial.rows[1].game.code && $0.kind == "import" && $0.rom?.hasSuffix(".sfrom") == true })
        #expect(Set(candidate.graph.screens[0].gameCodes) == initial.stockCodes)
        let placement = try #require(candidate.description.placements.first { $0.code == first.game.code })
        let rom = try #require(placement.rom), originalROM = URL(fileURLWithPath: first.game.romPath).appendingPathComponent(sourceName)
        #expect(candidate.objects[rom] == (try Data(contentsOf: originalROM)))
        let desktop = String(format: "pages/%03d/%@/%@.desktop", placement.page, first.game.code, first.game.code)
        let desktopData = try #require(candidate.files[desktop])
        let exec = try #require(SNESOneGameMenu.fields(desktopData)["exec"])
        #expect(exec == "/mnt/swifthakchi/hc-snes-superv --game \(first.game.code) --rom \(SNESLibraryMenu.namespace)/objects/\(rom)")
        try candidate.validate()
        var raw = try #require(JSONSerialization.jsonObject(with: candidate.manifest) as? [String: Any]); raw["version"] = 1
        let forged = try JSONDecoder().decode(SNESLibraryMenu.Manifest.self, from: JSONSerialization.data(withJSONObject: raw))
        let disguised = SNESLibraryMenu(description: forged, files: candidate.files, objects: candidate.objects, sources: candidate.sources,
            manifest: try SNESLibraryMenu.encode(forged), sourceSHA256: candidate.sourceSHA256)
        #expect(throws: (any Error).self) { try disguised.validate() }
        #expect(throws: (any Error).self) { try SNESLibraryMaterial.freeze(menu: candidate, in: root) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("SNES-Library-" + candidate.id.uuidString).path))
        let offline = try SNESLibraryMaterial.freezeCompatibilityCandidate(menu: candidate, in: root)
        let loaded = try SNESLibraryMaterial.loadCompatibilityCandidate(directory: offline.directory, expectedReviewSHA256: offline.reviewSHA256)
        #expect(loaded.menu.manifest == candidate.manifest)
        #expect(loaded.menu.objects == candidate.objects)
        if let fixture = ProcessInfo.processInfo.environment["HC_COMPAT_MENU_EXEC_FIXTURE"] {
            let reloadedDesktop = try #require(loaded.menu.files[desktop])
            let reloadedExec = try #require(SNESOneGameMenu.fields(reloadedDesktop)["exec"])
            #expect(reloadedExec == exec)
            try Data(reloadedExec.utf8).write(to: URL(fileURLWithPath: fixture), options: .atomic)
        }
        if let fixture = ProcessInfo.processInfo.environment["HC_COMPAT_MENU_ROM_FIXTURE"] {
            try #require(loaded.menu.objects[rom]).write(to: URL(fileURLWithPath: fixture), options: .atomic)
        }
        #expect(throws: (any Error).self) { try SNESLibraryMaterial.load(directory: offline.directory, expectedReviewSHA256: offline.reviewSHA256) }
        #expect(throws: (any Error).self) { try offline.validate() }
        let objectFile = offline.directory.appendingPathComponent("object-" + rom)
        try Data([0]).write(to: objectFile)
        #expect(throws: (any Error).self) { try SNESLibraryMaterial.loadCompatibilityCandidate(directory: offline.directory, expectedReviewSHA256: offline.reviewSHA256) }
        #expect(throws: (any Error).self) { try SNESLibraryStartupScripts.manifest(for: candidate) }
        let nativeCandidate = try candidate.withNativeArtwork()
        #expect(nativeCandidate.description.version == 4)
        try nativeCandidate.validate()
        #expect(nativeCandidate.objects[rom] == (try Data(contentsOf: originalROM)))
        for item in nativeCandidate.description.placements where item.kind != "stock" {
            let prefix=String(format:"pages/%03d/%@/%@",item.page,item.code,item.code)
            #expect(nativeCandidate.files[prefix+".png"] != nil)
            #expect(nativeCandidate.files[prefix+"_small.png"] != nil)
            let text=try #require(nativeCandidate.files[prefix+".desktop"])
            #expect(try SNESOneGameMenu.fields(text)["icon"] == nativeCandidate.consoleRoot+"/"+prefix+".png")
        }
        let nativeRoot=root.appendingPathComponent("candidate-native")
        try FileManager.default.createDirectory(at:nativeRoot,withIntermediateDirectories:true)
        let frozen=try SNESLibraryMaterial.freezeCompatibilityCandidate(menu:nativeCandidate,in:nativeRoot)
        let reloaded=try SNESLibraryMaterial.loadCompatibilityCandidate(directory:frozen.directory,expectedReviewSHA256:frozen.reviewSHA256)
        #expect(reloaded.menu.manifest == nativeCandidate.manifest)
        #expect(throws:(any Error).self){try SNESLibraryMaterial.load(directory:frozen.directory,expectedReviewSHA256:frozen.reviewSHA256)}
        #expect(throws:(any Error).self){try frozen.validate()}
        #expect(throws:(any Error).self){try SNESLibraryStartupScripts.manifest(for:nativeCandidate)}
        let offlineManifest=try SNESLibraryStartupScripts.compatibilityCandidateManifest(for:nativeCandidate)
        let manifestText=try #require(String(data:offlineManifest,encoding:.utf8))
        #expect(manifestText.hasPrefix("SWIFTHAKCHI_SNES_LIBRARY_V4\n"))
        #expect(manifestText.contains(" \(first.game.code) compat "))
        #expect(manifestText.contains("OBJECT \(rom) "))
        #expect(manifestText.contains("_small.png "))
        #expect(try nativeCandidate.withNativeArtwork().manifest == nativeCandidate.manifest)
        let rejectedRoot=root.appendingPathComponent("no-production")
        try FileManager.default.createDirectory(at:rejectedRoot,withIntermediateDirectories:true)
        #expect(throws:(any Error).self){try SNESLibraryMaterial.freeze(menu:nativeCandidate,in:rejectedRoot)}
        #expect(try FileManager.default.contentsOfDirectory(atPath:rejectedRoot.path).isEmpty)
        let candidateGuard = try SNESLibraryMaterialGuard.prepareCompatibilityCandidate(frozen)
        try candidateGuard.require()
        #expect(throws:(any Error).self){try SNESLibraryMaterialGuard.prepare(frozen)}
        let mismatched = SNESLibraryMaterial(directory:frozen.directory,reviewSHA256:frozen.reviewSHA256,menu:candidate)
        #expect(throws:(any Error).self){try SNESLibraryMaterialGuard.prepareCompatibilityCandidate(mismatched)}
        let thumbnail=try #require(nativeCandidate.description.files.first(where:{$0.path.hasSuffix("_small.png")}))
        try Data([0]).write(to:frozen.directory.appendingPathComponent("file-"+thumbnail.sha256))
        #expect(throws:(any Error).self){try candidateGuard.require()}
        #expect(throws:(any Error).self){try SNESLibraryMaterial.loadCompatibilityCandidate(directory:frozen.directory,expectedReviewSHA256:frozen.reviewSHA256)}
    }
}
