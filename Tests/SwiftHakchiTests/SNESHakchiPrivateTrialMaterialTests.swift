import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

/// Optional local-only preparation. No game data is part of this test source.
@MainActor struct SNESHakchiPrivateTrialMaterialTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_SNES_GAME_TRIAL_OUTPUT"] != nil))
    func preparesSelectedLocalGameWithoutOpeningUSB() async throws {
        let env = ProcessInfo.processInfo.environment
        let outputPath = try #require(env["HC_SNES_GAME_TRIAL_OUTPUT"])
        let operationPath = try #require(env["HC_SNES_ORIGINAL_OPERATION"])
        let reviewSHA = try #require(env["HC_SNES_ORIGINAL_REVIEW"])
        let originalsPath = try #require(env["HC_SNES_ORIGINAL_GAMES"])
        let gamePath = try #require(env["HC_SNES_GAME_DIRECTORY"])
        let code = try #require(env["HC_SNES_GAME_CODE"])
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        guard outputPath.hasPrefix("/"), output.standardizedFileURL == output.resolvingSymlinksInPath(),
              try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty else { throw SNESRuntimeBinding.failure() }
        let raw = try PinnedFELInputs.load(), inputs = RecoveryBootInputs(fes1: raw.fes1, uboot: raw.uboot, bootImage: raw.bootImage)
        let journal = try await SNESFirmwareJournal.reopen(operation: URL(fileURLWithPath: operationPath), reviewSHA256: reviewSHA, recovery: inputs)
        let accepted: SNESFirmwareAcceptedInstall
        do { accepted = try await journal.acceptedInstall(); try await journal.close() }
        catch { try? await journal.close(); throw error }
        let originals = try SNESOriginalGamesPackage.load(directory: URL(fileURLWithPath: originalsPath), accepted: accepted).frame
        let gameDirectory = URL(fileURLWithPath: gamePath, isDirectory: true)
        guard gameDirectory.lastPathComponent == code else { throw SNESLibraryMenu.failure() }
        let desktop = try String(contentsOf: gameDirectory.appendingPathComponent(code + ".desktop"), encoding: .utf8)
        var game = Game(code: code, desktopContent: desktop, consoleType: .snesUsa, source: .local)
        game.romPath = gameDirectory.path
        let initial = try SNESLibraryCompatibility.review(games: [game], originals: originals)
        let row = try #require(initial.rows.first)
        // This private, memory-only trial can explicitly choose a local copy
        // of an included game without changing the console's existing copy.
        let allowDuplicate = env["HC_SNES_RAM_TRIAL_ALLOW_DUPLICATE"] == "1"
        guard row.source != nil, row.matches.isEmpty || (allowDuplicate && row.matches.count == 1) else { throw SNESLibraryMenu.failure() }
        // The user chose this game specifically for the alternate-player trial.
        let trialRow = SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
            issue: "Selected for the temporary compatibility test", matches: row.matches, evidence: row.evidence, preparationError: .knownCompatibilityReview)
        let review = SNESLibraryCompatibility(rows: [trialRow], stockCodes: initial.stockCodes, stockPayloadSHA256: initial.stockPayloadSHA256)
        var draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
            selected: [code], structure: .init(), order: .title)
        if !row.matches.isEmpty { try draft.setDecision(code, resolution: .keepImported) }
        let navigation = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.hakchiModuleMenu(artwork: navigation)
        let material = try SNESLibraryMaterial.freezeModule(menu: menu, in: output)
        try material.validate()
        let result = try JSONSerialization.data(withJSONObject: ["material": material.directory.path, "reviewSHA256": material.reviewSHA256, "code": code], options: [.sortedKeys])
        let resultURL = output.appendingPathComponent("private-result.json")
        try result.write(to: resultURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: resultURL.path)
    }
}
