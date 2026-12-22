import Foundation
import SwiftHakchiCore

/// A separate accepted-v4 entry point. Only inert preparation and RAM/read-only services are reachable.
enum SNESLibraryStartupDiagnostic {
    static func runIfPresent(_ args: [String],
        loadInputs: @Sendable () async throws -> RecoveryBootInputs = { try PayloadService.shared.pinnedRecoveryInputs() },
        loadModules: @Sendable () async throws -> SNESHakchiModuleRelease.Modules = {
            try await SNESHakchiModuleRelease.loadForSync()
        },
        requireOperation: @Sendable (URL) throws -> Void = { try SNESFirmwareJournalPolicy.requireOperation($0) },
        checkHost: @Sendable () async throws -> Void = { try RecoveryProbeUSBRegistry.requireOrdinaryAppClosed() },
        makePreflightIO: @Sendable (SNESStartupAdapterCandidate, SNESMenuStartupParent) throws -> any SNESStartupPreflightIO = { candidate, parent in try NativeSNESStartupPreflightIO(candidate: candidate, parent: parent) },
        makeTrialIO: @Sendable (PreparedSNESStartupTrial) throws -> any SNESStartupTrialIO = { NativeSNESStartupTrialIO(trial: $0) },
        progress: @escaping RecoveryProgressSink = { _ in }) async throws -> String? {
        var args = args
        let directCommands = ["--stage-snes-direct-game", "--stage-snes-direct-player", "--inspect-snes-direct-game", "--start-snes-direct-game", "--observe-snes-direct-sram"]
        let gameCommands = directCommands + ["--stage-snes-hakchi-game", "--inspect-snes-hakchi-game", "--start-snes-hakchi-game"]
        var displayMode: String?
        if gameCommands.contains(args.first ?? ""), let last = args.last, last.hasPrefix("--display-mode=") {
            let selected = String(last.dropFirst("--display-mode=".count))
            guard directCommands.contains(args.first ?? ""), ["pixel-perfect", "keep-aspect-ratio", "crt-filter"].contains(selected) else { throw SNESRuntimeBinding.failure() }
            displayMode = selected; args.removeLast()
        }
        let observingSRAM = args.first == "--observe-snes-direct-sram"
        let directMode = directCommands.contains(args.first ?? "")
        let stagingPlayer = args.first == "--stage-snes-direct-player"
        let stagingGame = args.first == "--stage-snes-hakchi-game" || args.first == "--stage-snes-direct-game"
        let inspectingGame = args.first == "--inspect-snes-hakchi-game" || args.first == "--inspect-snes-direct-game"
        let switchingGame = args.first == "--start-snes-hakchi-game" || args.first == "--start-snes-direct-game"
        let reviewedGame = inspectingGame || switchingGame || stagingPlayer || observingSRAM, hasGame = stagingGame || reviewedGame
        if args.first == "--stage-snes-hakchi-module" || hasGame {
            func path(_ value: String) -> Bool { value.hasPrefix("/") && !value.contains("\0") && value.utf8.count <= 4096 }
            let count = directMode ? (stagingGame ? 11 : stagingPlayer ? 13 : observingSRAM ? 16 : 15) : (reviewedGame ? 12 : stagingGame ? 10 : 6)
            guard args.count == count, SNESDataSnapshotChunk.isDigest(args[2]),
                  [1, 3, 4, 5].allSatisfy({ path(args[$0]) }) else { throw SNESRuntimeBinding.failure() }
            if directMode {
                let owner = args[observingSRAM ? count - 2 : count - 1]
                guard SNESHakchiTemporaryDirectLaunch.BundledOwner(rawValue: owner) != nil || path(owner) else { throw SNESRuntimeBinding.failure() }
            }
            if observingSRAM { guard args[count - 1] == "bundled" || path(args[count - 1]) else { throw SNESRuntimeBinding.failure() } }
            if hasGame {
                guard path(args[6]), SNESDataSnapshotChunk.isDigest(args[7]),
                      args[8].range(of: #"^CLV-U-[A-Z0-9]{5}$"#, options: .regularExpression) != nil,
                      let nonce = UUID(uuidString: args[9]), nonce.uuidString == args[9] else { throw SNESRuntimeBinding.failure() }
            }
            if reviewedGame {
                guard let id = UUID(uuidString: args[10]), id.uuidString == args[10], args[11].utf8.count <= 1024,
                      let receipt = Data(base64Encoded: args[11]), !receipt.isEmpty, receipt.base64EncodedString() == args[11] else { throw SNESRuntimeBinding.failure() }
            }
            if directMode && !stagingGame && !stagingPlayer {
                guard let id = UUID(uuidString: args[12]), id.uuidString == args[12], args[13].utf8.count <= 1024,
                      let receipt = Data(base64Encoded: args[13]), !receipt.isEmpty, receipt.base64EncodedString() == args[13] else { throw SNESRuntimeBinding.failure() }
            }
            let operation = URL(fileURLWithPath: args[1]); try requireOperation(operation)
            await progress(.checkingMaterial)
            let inputs = try await loadInputs(); _ = try inputs.prepare()
            let modules = try await loadModules()
            let directInputs: SNESHakchiTemporaryGameDelivery.DirectInputs?
            if directMode {
                let ownerArgument = args[observingSRAM ? count - 2 : count - 1]
                let owner: Data
                if let selection = SNESHakchiTemporaryDirectLaunch.BundledOwner(rawValue: ownerArgument) {
                    owner = try SNESHakchiTemporaryDirectLaunch.bundledOwner(selection)
                }
                else { owner = try RecoveryMaterialReader.readFile(at: URL(fileURLWithPath: ownerArgument), maximumBytes: 4 * 1024 * 1024) }
                try SNESHakchiTemporaryDirectLaunch.validateOwner(owner)
                directInputs = .init(modules: modules, owner: owner, displayMode: displayMode)
            } else { directInputs = nil }
            let journal = try await SNESFirmwareJournal.reopen(operation: operation, reviewSHA256: args[2], recovery: inputs)
            let parent: SNESMenuStartupParent, candidate: SNESStartupAdapterCandidate
            do {
                candidate = try SNESStartupAdapterCandidate.load(directory: URL(fileURLWithPath: args[3]))
                guard (hasGame ? [15,16] : [15,16,17,18]).contains(candidate.libraryRecipeVersion) else { throw SNESRuntimeBinding.failure() }
                if [17,18].contains(candidate.libraryRecipeVersion) {
                    parent = try await journal.directModuleStartupParent(targetRecipe: candidate.libraryRecipeVersion, modules: modules, currentData: .init(directory: candidate.backup.directory, manifestSHA256: candidate.backup.manifestSHA256))
                }
                else if candidate.libraryRecipeVersion == 16 { parent = try await journal.verifiedSaveModuleStartupParent(modules: modules) }
                else { parent = try await journal.hakchiModuleStartupParent(modules: modules) }
                try await journal.close()
            }
            catch { try? await journal.close(); throw error }
            let archive: Data?
            if hasGame { archive = nil }
            else {
                switch candidate.libraryRecipeVersion {
                case 17, 18: archive = try SNESHakchiModuleRuntime.prepareDirectModule(modules).archive
                case 16: archive = try SNESHakchiModuleRuntime.prepareSavePublicationCandidate(modules).archive
                case 15: archive = try SNESHakchiModuleRuntime.prepare(modules).archive
                default: throw SNESLibraryMenu.failure()
                }
            }
            try parent.require(candidate)
            let trial = try PreparedSNESStartupTrial.prepare(candidate: candidate, evidence: URL(fileURLWithPath: args[4]), recovery: inputs, parent: parent)
            let started = try SNESStartupTrialResult.loadStarted(directory: URL(fileURLWithPath: args[5]), trial: trial)
            let material = try hasGame ? SNESLibraryMaterial.load(directory: URL(fileURLWithPath: args[6]), expectedReviewSHA256: args[7]) : nil
            if let material, let nonce = UUID(uuidString: args[9]) {
                if let directInputs { _ = try SNESHakchiTemporaryGame.prepareDirect(menu: material.menu, code: args[8], nonce: nonce, modules: directInputs.modules, owner: directInputs.owner, displayMode: directInputs.displayMode, deviceVersion: candidate.managementVersion) }
                else { _ = try SNESHakchiTemporaryGame.prepare(menu: material.menu, code: args[8], nonce: nonce) }
            }
            let directProof: SNESHakchiTemporaryGameHandoff.DirectProof?
            if let directInputs, !stagingGame, !stagingPlayer, let challenge = UUID(uuidString: args[12]), let receipt = Data(base64Encoded: args[13]) {
                directProof = .init(modules: directInputs.modules, owner: directInputs.owner, challenge: challenge, receipt: receipt, displayMode: directInputs.displayMode)
            } else { directProof = nil }
            let sramHelper: Data?
            if observingSRAM {
                guard let directInputs else { throw SNESRuntimeBinding.failure() }
                let reader = args[count - 1]
                let helper = try reader == "bundled" ? SNESTemporarySRAMObservation.bundledHelper() :
                    RecoveryMaterialReader.readFile(at: URL(fileURLWithPath: reader), maximumBytes: 262144)
                _ = try SNESTemporarySRAMObservation.readerOption(helperDigest: BackupManifest.digest(helper), ownerDigest: BackupManifest.digest(directInputs.owner))
                let elf = try ARMRuntimeELF(data: helper)
                guard elf.type == 2, elf.interpreter == nil, elf.dependencies.isEmpty else { throw SNESRuntimeBinding.failure() }
                sramHelper = helper
            } else { sramHelper = nil }
            if reviewedGame, let material, let nonce = UUID(uuidString: args[9]), let id = UUID(uuidString: args[10]), let receipt = Data(base64Encoded: args[11]) {
                if stagingPlayer, let directInputs {
                    let request = try SNESHakchiTemporaryGameDelivery.prepare(menu: material.menu, code: args[8], nonce: nonce,
                        expected: SNESStartupTrialExpectation.checked(trial), challenge: id, direct: directInputs)
                    _ = try request.staged(from: receipt)
                } else {
                    _ = try SNESHakchiTemporaryGameHandoff.prepare(menu: material.menu, code: args[8], nonce: nonce, stageChallenge: id,
                        stageReceipt: receipt, expected: SNESStartupTrialExpectation.checked(trial), challenge: UUID(), direct: directProof)
                }
            }
            try await checkHost(); try trial.validateCurrent()
            let io = NativeSNESStartupTrialIO(trial: trial)
            var trialCode: String?
            var stageChallenge: UUID?, stageReceipt: Data?, inspectionReceipt: Data?, switchReceipt: Data?, playerProof: SNESHakchiTemporaryGameHandoff.DirectProof?
            var sramObservation: SNESTemporarySRAMObservation.Value?
            do {
                guard try await io.inventory() == [started.after] else { throw SNESRuntimeBinding.failure() }
                try await io.connect(expected: started.after)
                if observingSRAM, let material, let nonce = UUID(uuidString: args[9]), let id = UUID(uuidString: args[10]),
                   let receipt = Data(base64Encoded: args[11]), let directProof, let sramHelper {
                    sramObservation = try await io.observeDirectSRAM(started: started, menu: material.menu, code: args[8], nonce: nonce,
                        stageChallenge: id, stageReceipt: receipt, direct: directProof, helper: sramHelper)
                } else if switchingGame, let material, let nonce = UUID(uuidString: args[9]), let id = UUID(uuidString: args[10]), let receipt = Data(base64Encoded: args[11]) {
                    switchReceipt = try await io.switchHakchiGame(started: started, menu: material.menu, code: args[8], nonce: nonce, stageChallenge: id, stageReceipt: receipt, direct: directProof)
                } else if inspectingGame, let material, let nonce = UUID(uuidString: args[9]), let id = UUID(uuidString: args[10]), let receipt = Data(base64Encoded: args[11]) {
                    inspectionReceipt = try await io.inspectHakchiGame(started: started, menu: material.menu, code: args[8], nonce: nonce, stageChallenge: id, stageReceipt: receipt, direct: directProof)
                } else if stagingPlayer, let material, let directInputs, let nonce = UUID(uuidString: args[9]), let id = UUID(uuidString: args[10]), let receipt = Data(base64Encoded: args[11]) {
                    let request = try SNESHakchiTemporaryGameDelivery.prepare(menu: material.menu, code: args[8], nonce: nonce,
                        expected: SNESStartupTrialExpectation.checked(trial), challenge: id, direct: directInputs)
                    let game = try request.staged(from: receipt)
                    playerProof = try await io.stageDirectPlayer(started: started, menu: material.menu, code: args[8], nonce: nonce,
                        game: game, modules: directInputs.modules, owner: directInputs.owner, displayMode: directInputs.displayMode)
                } else if let material, let nonce = UUID(uuidString: args[9]) {
                    let game = try await io.stageHakchiGame(started: started, menu: material.menu, code: args[8], nonce: nonce, direct: directInputs)
                    trialCode = game.game.code; stageChallenge = game.challenge; stageReceipt = game.receipt
                } else {
                    guard let archive else { throw SNESRuntimeBinding.failure() }
                    try await io.stageHakchiModule(started: started, archive: archive)
                }
                await io.disconnect()
            } catch { await io.disconnect(); throw error }
            var response: [String: Any] = ["status": switchingGame ? "The temporary menu process started in memory. Check the console screen; the game has not been tested yet." : inspectingGame ? "The staged game and player passed a read-only check. The game menu has not been changed." : stagingGame ? "The temporary game files were checked and staged in memory. The game menu has not been changed." : stagingPlayer ? "The temporary direct player was checked and loaded into memory. The game menu has not been changed." : "The temporary player was checked and loaded into memory. No game was started.",
                "firmwareWritten": false, "persistentModuleInstalled": false, "gameplayConfirmed": false]
            if let trialCode { response["temporaryGameCode"] = trialCode }
            if let stageChallenge, let stageReceipt { response["stageChallenge"] = stageChallenge.uuidString; response["stageReceipt"] = stageReceipt.base64EncodedString() }
            if let playerProof { response["playerChallenge"] = playerProof.challenge.uuidString; response["playerReceipt"] = playerProof.receipt.base64EncodedString() }
            if directMode { response["trialNote"] = "This temporary test allows one initial launch and, after a clean exit with a save file, one reload. Trial saves are kept in memory and are lost when power is removed." }
            if let displayMode { response["displayMode"] = displayMode }
            if let inspectionReceipt { response["inspectionReceipt"] = inspectionReceipt.base64EncodedString() }
            if let switchReceipt { response["switchReceipt"] = switchReceipt.base64EncodedString() }
            if let sramObservation {
                response["status"] = "A snapshot of the temporary game folder was taken. It does not confirm a completed or permanent save."
                response["saveCompletionVerified"] = false
                response["temporarySRAMPresent"] = sramObservation.sha256 != nil
                response["temporarySRAMBytes"] = sramObservation.size
                response["temporarySRAMSHA256"] = sramObservation.sha256 ?? "-"
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: response, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
        }
        let library = ["--prepare-snes-library-startup", "--preflight-snes-library-startup", "--test-snes-library-startup", "--check-snes-library-startup"]
        let prior = ["--prepare-snes-menu-startup", "--preflight-snes-menu-startup", "--test-snes-menu-startup", "--check-snes-menu-startup"]
        let parallel = ["--prepare-snes-parallel-startup", "--preflight-snes-parallel-startup", "--test-snes-parallel-startup", "--check-snes-parallel-startup"]
        let combined = ["--prepare-snes-combined-startup", "--preflight-snes-combined-startup", "--test-snes-combined-startup", "--check-snes-combined-startup"]
        let queued = ["--prepare-snes-queued-startup", "--preflight-snes-queued-startup", "--test-snes-queued-startup", "--check-snes-queued-startup"]
        let concurrent = ["--prepare-snes-concurrent-startup", "--preflight-snes-concurrent-startup", "--test-snes-concurrent-startup", "--check-snes-concurrent-startup"]
        let hakchi = ["--prepare-snes-hakchi-startup", "--preflight-snes-hakchi-startup", "--test-snes-hakchi-startup", "--check-snes-hakchi-startup"]
        let verifiedSave = ["--prepare-snes-verified-save-startup", "--preflight-snes-verified-save-startup", "--test-snes-verified-save-startup", "--check-snes-verified-save-startup"]
        let directStartup = ["--prepare-snes-persistent-player-startup", "--preflight-snes-persistent-player-startup", "--test-snes-persistent-player-startup", "--check-snes-persistent-player-startup"]
        guard let mode = args.first, let index = directStartup.firstIndex(of: mode) ?? library.firstIndex(of: mode) ?? parallel.firstIndex(of: mode) ?? combined.firstIndex(of: mode) ?? queued.firstIndex(of: mode) ?? concurrent.firstIndex(of: mode) ?? hakchi.firstIndex(of: mode) ?? verifiedSave.firstIndex(of: mode) else { return nil }
        let isHakchi = hakchi.contains(mode)
        let isVerifiedSave = verifiedSave.contains(mode)
        let isConcurrent = concurrent.contains(mode)
        let isQueued = queued.contains(mode)
        let isParallel = parallel.contains(mode)
        let isCombined = combined.contains(mode)
        let candidateArgument = args.count > 3 ? args[3] : nil
        var translated = args; translated[0] = prior[index]
        return try await SNESMenuStartupDiagnostic.runIfPresent(translated,
            resolveParent: { journal in
                if directStartup.contains(mode) {
                    if index == 0 { return try await journal.directModuleStartupParent() }
                    guard let candidateArgument else { throw SNESRuntimeBinding.failure() }
                    let saved = try SNESStartupAdapterCandidate.load(directory: URL(fileURLWithPath: candidateArgument))
                    guard [17,18].contains(saved.libraryRecipeVersion) else { throw SNESRuntimeBinding.failure() }
                    return try await journal.directModuleStartupParent(targetRecipe: saved.libraryRecipeVersion, currentData: .init(directory: saved.backup.directory, manifestSHA256: saved.backup.manifestSHA256))
                }
                if isVerifiedSave { return try await journal.verifiedSaveModuleStartupParent(modules: loadModules()) }
                if isHakchi { return try await journal.hakchiModuleStartupParent(modules: loadModules()) }
                if isConcurrent { return try await journal.concurrentLibraryStartupParent() }
                if isQueued { return try await journal.queuedLibraryStartupParent() }
                if isCombined { return try await journal.combinedLibraryStartupParent() }
                if isParallel { return try await journal.parallelLibraryStartupParent() }
                return try await journal.libraryStartupParent()
            }, loadInputs: loadInputs,
            requireOperation: requireOperation, checkHost: checkHost, makePreflightIO: makePreflightIO,
            makeTrialIO: makeTrialIO, progress: progress)
    }
}
