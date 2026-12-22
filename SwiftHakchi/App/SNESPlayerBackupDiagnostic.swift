import Foundation
import SwiftHakchiCore

/// Captures current console data and prepares the optional player against that
/// backup. Uses the same installed-startup checks and snapshot writer as setup.
enum SNESPlayerBackupDiagnostic {
    static func runIfPresent(_ args: [String],
        loadInputs: @Sendable () async throws -> RecoveryBootInputs = { try await PayloadService.shared.pinnedRecoveryInputs() },
        requireOperation: @Sendable (URL) throws -> Void = { try SNESFirmwareJournalPolicy.requireOperation($0) },
        checkHost: @Sendable () async throws -> Void = { try await RecoveryProbeUSBRegistry.requireOrdinaryAppClosed() },
        makeIO: @Sendable (SNESPreparationSource) -> any SNESDataSnapshotIO = { NativeSNESDataSnapshotIO(source: $0) },
        progress: @escaping RecoveryProgressSink = { _ in },
        detail: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> String? {
        guard args.first == "--backup-snes-player-startup" else { return nil }
        guard args.count == 4, SNESDataSnapshotChunk.isDigest(args[2]),
              [args[1], args[3]].allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") && $0.utf8.count <= 4096 }) else { throw SNESRuntimeBinding.failure() }
        let operation = URL(fileURLWithPath: args[1]), destination = URL(fileURLWithPath: args[3])
        try requireOperation(operation)
        let store = try RecoveryBootSnapshotStore(root: destination)
        try await store.checkWritableDestination()
        await progress(.checkingMaterial)
        let inputs = try await loadInputs()
        _ = try inputs.prepare()
        let journal = try await SNESFirmwareJournal.reopen(operation: operation, reviewSHA256: args[2], recovery: inputs)
        do {
            let accepted = try await journal.acceptedInstall()
            try SNESFirmwareMaterial.requireInstallableRecipe(18, parentRecipe: accepted.material.trial.candidate.libraryRecipeVersion)
            let startup = try SNESDataSnapshotInstalledStartup(accepted: accepted)
            let source = accepted.material.source, plan = try source.dataSnapshotPlan()
            guard let available = try SNESBackupCapacity.available(at: destination), available >= Int64(plan.byteCount) + 32 * 1024 * 1024 else {
                throw RecoveryProbeError.refused("Free up space on the Mac for the new SNES backup.")
            }
            try Task.checkCancellation(); try startup.validate(); try await checkHost()
            let captured = try await SNESDataSnapshotService().captureAndSave(source: source, inputs: inputs, io: makeIO(source), installedStartup: startup,
                progress: progress, detail: detail, save: { result in
                    try await store.saveSNESDataSnapshotWithReceipt(result, verify: { _ in try startup.validate(); try source.revalidate() })
                })
            let backup = captured.backup
            do {
                let parent = try await journal.directModuleStartupParent(currentData: backup)
                let saved = try await store.saveSNESStartupCandidateWithReceipt(parent.candidate, verify: { url in
                    try parent.require(SNESStartupAdapterCandidate.load(directory: url))
                })
                try await journal.close()
                let result: [String: Any] = ["backup": backup.directory.path, "backupManifestSHA256": backup.manifestSHA256,
                    "candidate": saved.directory.path, "parentOperation": operation.path, "parentReviewSHA256": args[2],
                    "imageSHA256": BackupManifest.digest(parent.candidate.image), "imageBytes": parent.candidate.image.count,
                    "USBOpened": true, "firmwareWritten": false, "dataBackupCreated": true,
                    "status": "Saved and verified the current console backup on this Mac. The player startup files are ready for a temporary check."]
                return String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted]), as: UTF8.self)
            } catch {
                throw RecoveryProbeError.refused("Your verified backup is at \(backup.directory.path). Preparing the player startup stopped. \(error.localizedDescription)")
            }
        } catch { try? await journal.close(); throw error }
    }
}
