import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

@MainActor struct SNESLibrarySyncPlanTests {
    @Test func moduleBackedMenuCreatesRecoverableReviewForTheModuleStartupOnly() async throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let fixture = SNESLibraryMaterialTests(), (initial, originals) = try fixture.fixture(root, count: 1), row = initial.rows[0]
        let special = SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [special], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals,
            cache: SNESLibraryObjectCache.prepare(review: review), selected: [row.game.code], structure: .init(), order: .title)
        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.compatibilityMenuCandidate(sessions: [row.game.code: Data([7] + Array(repeating: 0, count: 15))],
                                                       epoch: 4, artwork: art, useHakchiModule: true).withNativeArtwork()
        let material = try SNESLibraryMaterial.freezeModule(menu: menu, in: root)
        try material.validate()
        let backup = try await SNESLibraryRestoreTests().backup(root, originals: originals)
        let reference = SNESLibraryInstallationReference(hwid: backup.inventory.hwid, operationID: UUID(), reviewSHA256: String(repeating: "c", count: 64),
            catalog: root.appendingPathComponent("SNES-Original-Games-" + UUID().uuidString), catalogSHA256: String(repeating: "d", count: 64))
        let plan = try SNESLibrarySyncPlan.prepareModule(material: material, backup: backup, before: backup.inventory,
            capacity: backup.inventory.capacity, installation: reference, originals: originals)
        #expect(plan.requiredUSBVersion == 0x6a0c)
        #expect(plan.projection.canFit && plan.material.menu.manifest == menu.manifest)
        let withoutRuntime = try SNESLibraryCapacity.projectCompatibilityCandidate(menu: menu, inventory: backup.inventory.capacity,
            expectedContext: backup.inventory.contextSHA256)
        #expect(plan.projection.neededToCopy >= withoutRuntime.neededToCopy + Int64(SNESHakchiModuleRuntime.archiveBytes))
        #expect(try SNESLibraryStartupScripts.manifest(for: menu) == SNESLibraryStartupScripts.compatibilityCandidateManifest(for: menu))
        let challenge = UUID()
        let reviewed = try SNESLibraryCopyCommands.prepareReviewed(menu: menu, before: backup.inventory,
            runtimeSHA256: String(repeating: "b", count: 64), challenge: challenge)
        #expect(reviewed.wireSHA256 == plan.wireSHA256)
        #expect(throws: (any Error).self) {
            try SNESLibraryCopyCommands.prepare(menu: menu, before: backup.inventory,
                runtimeSHA256: String(repeating: "b", count: 64), challenge: challenge)
        }
        let reopened = try SNESLibrarySyncPlan.load(data: plan.data, expectedReviewSHA256: plan.reviewSHA256, originals: originals, purpose: .recovery)
        #expect(reopened.requiredUSBVersion == 0x6a0c && reopened.material.menu.manifest == menu.manifest)
        let corrected = try SNESLibrarySyncPlan.prepareModule(material: material, backup: backup, before: backup.inventory,
            capacity: backup.inventory.capacity, installation: reference, originals: originals, requiredUSBVersion: 0x6a0d)
        #expect(corrected.requiredUSBVersion == 0x6a0d)
        let recovered = try SNESLibrarySyncPlan.load(data: corrected.data, expectedReviewSHA256: corrected.reviewSHA256, originals: originals, purpose: .recovery)
        #expect(recovered.requiredUSBVersion == 0x6a0d && recovered.material.menu.manifest == menu.manifest)
        _ = try SNESLibrarySyncPlan.identity(data: corrected.data)
        let upgraded = try SNESLibrarySyncPlan.prepareModule(material: material, backup: backup, before: backup.inventory,
            capacity: backup.inventory.capacity, installation: reference, originals: originals, requiredUSBVersion: 0x6a0e)
        #expect(upgraded.material.menu.manifest == menu.manifest)
        let directMenu = try draft.compatibilityMenuCandidate(sessions: [row.game.code: Data([7] + Array(repeating: 0, count: 15))],
            epoch: 4, artwork: art, useHakchiModule: true, direct: true).withNativeArtwork()
        let separate = root.appendingPathComponent("direct")
        try FileManager.default.createDirectory(at: separate, withIntermediateDirectories: false)
        let directMaterial = try SNESLibraryMaterial.freezeModule(menu: directMenu, in: separate)
        let directPlan = try SNESLibrarySyncPlan.prepareModule(material: directMaterial, backup: backup, before: backup.inventory,
            capacity: backup.inventory.capacity, installation: reference, originals: originals, requiredUSBVersion: 0x6a0e)
        let reloaded = try SNESLibrarySyncPlan.load(data: directPlan.data, expectedReviewSHA256: directPlan.reviewSHA256, originals: originals, purpose: .recovery)
        #expect(reloaded.requiredUSBVersion == 0x6a0e && reloaded.material.menu.usesDirectModulePlayer)
        let recoveryPlan = try SNESLibrarySyncPlan.prepareModule(material: directMaterial, backup: backup, before: backup.inventory,
            capacity: backup.inventory.capacity, installation: reference, originals: originals, requiredUSBVersion: 0x6a0f)
        let replay = try SNESLibrarySyncPlan.load(data: recoveryPlan.data, expectedReviewSHA256: recoveryPlan.reviewSHA256, originals: originals, purpose: .recovery)
        #expect(replay.requiredUSBVersion == 0x6a0f && replay.material.menu.usesDirectModulePlayer)
        #expect(replay.material.menu.manifest == reloaded.material.menu.manifest)
        #expect(recoveryPlan.reviewSHA256 != directPlan.reviewSHA256)
        #expect(throws: (any Error).self) {
            try SNESLibrarySyncPlan.prepareModule(material: directMaterial, backup: backup, before: backup.inventory,
                capacity: backup.inventory.capacity, installation: reference, originals: originals, requiredUSBVersion: 0x6a0d)
        }
        #expect(throws: (any Error).self) {
            try SNESLibrarySyncPlan.prepareModule(material: material, backup: backup, before: backup.inventory,
                capacity: backup.inventory.capacity, installation: reference, originals: originals, requiredUSBVersion: 0x6a10)
        }
        #expect(throws: (any Error).self) {
            try SNESLibrarySyncPlan.prepare(material: material, backup: backup, before: backup.inventory,
                capacity: backup.inventory.capacity, installation: reference, originals: originals)
        }
    }
    func fixture(_ root: URL) async throws -> (SNESLibraryMaterial, SNESLibraryBackup, SNESOriginalGamesFrame, SNESLibraryInstallationReference) {
        let fixture = SNESLibraryMaterialTests(), (review, originals) = try fixture.fixture(root), menu = try fixture.menu(review, originals)
        let material = try SNESLibraryMaterial.freeze(menu: menu, in: root), backup = try await SNESLibraryRestoreTests().backup(root, originals: originals)
        let reference = SNESLibraryInstallationReference(hwid: backup.inventory.hwid, operationID: UUID(), reviewSHA256: String(repeating: "c", count: 64),
            catalog: root.appendingPathComponent("SNES-Original-Games-" + UUID().uuidString), catalogSHA256: String(repeating: "d", count: 64))
        return (material, backup, originals, reference)
    }
    @Test func inertReviewKeepsTheExactRecoveryAndCopyScope() async throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (material, backup, originals, reference) = try await fixture(root)
        let plan = try SNESLibrarySyncPlan.prepare(material: material, backup: backup, before: backup.inventory,
            capacity: backup.inventory.capacity, installation: reference, originals: originals)
        try plan.requireSources()
        #expect(plan.material.menu.id == material.menu.id)
        #expect(plan.before.snapshotSHA256 == backup.inventory.snapshotSHA256)
        #expect(plan.wireSHA256 == BackupManifest.digest(try SNESLibraryStartupScripts.manifest(for: material.menu)))
        #expect(plan.projection.canFit && plan.reviewSHA256 == BackupManifest.digest(plan.data))
        let json = try #require(JSONSerialization.jsonObject(with: plan.data) as? [String: Any])
        #expect(json["scope"] as? String == "native-snes-library-review")
        #expect(json["requiredUSBVersion"] as? Int == 0x6a07)
        let raw = try SNESLibrarySyncPlan.load(data: plan.data, expectedReviewSHA256: plan.reviewSHA256, originals: originals)
        #expect(raw.reviewSHA256 == plan.reviewSHA256)
        let source = try #require(material.menu.sources.first { $0.name.hasSuffix(".desktop") })
        try Data("changed".utf8).write(to: URL(fileURLWithPath: source.directory).appendingPathComponent(source.name))
        #expect(throws: (any Error).self) { try plan.requireSources() }
    }
    @Test(arguments: [UInt16(0x6a0c), UInt16(0x6a0d)]) func normalArtworkMenuCanStillSyncAfterModuleStartup(_ version: UInt16) async throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (oldMaterial, backup, originals, reference) = try await fixture(root)
        let menu = try oldMaterial.menu.withNativeArtwork()
        let native = root.appendingPathComponent("native")
        try FileManager.default.createDirectory(at: native, withIntermediateDirectories: false)
        let material = try SNESLibraryMaterial.freeze(menu: menu, in: native)
        let plan = try SNESLibrarySyncPlan.prepare(material: material, backup: backup, before: backup.inventory,
            capacity: backup.inventory.capacity, installation: reference, originals: originals, requiredUSBVersion: version)
        #expect(plan.requiredUSBVersion == version)
        let reopened = try SNESLibrarySyncPlan.load(data: plan.data, expectedReviewSHA256: plan.reviewSHA256, originals: originals)
        #expect(reopened.requiredUSBVersion == version)
    }
    @Test(arguments: ["different-save", "different-console", "missing-space", "changed-backup", "unknown-field"])
    func invalidRecoveryAndCapacityCannotBecomeAnActionableReview(_ fault: String) async throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (material, backup, originals, originalReference) = try await fixture(root)
        var before = backup.inventory, reference = originalReference
        if fault == "different-save" {
            let raw = Data(String(decoding: before.rawFrame, as: UTF8.self).replacingOccurrences(of: BackupManifest.digest(Data("{}".utf8)), with: BackupManifest.digest(Data("[]".utf8))).utf8)
            before = try SNESLibraryInventory(raw: raw, challenge: before.challenge, contextSHA256: before.contextSHA256, hwid: before.hwid, catalogSHA256: before.catalogSHA256)
        }
        if fault == "different-console" { reference = .init(hwid: String(repeating: "2", count: 32), operationID: reference.operationID,
            reviewSHA256: reference.reviewSHA256, catalog: reference.catalog, catalogSHA256: reference.catalogSHA256) }
        if fault == "changed-backup" { try Data("[]".utf8).write(to: backup.directory.appendingPathComponent("data-0/file-0000.bin")) }
        if fault == "unknown-field" {
            let plan = try SNESLibrarySyncPlan.prepare(material: material, backup: backup, before: before, capacity: before.capacity, installation: reference, originals: originals)
            var json = try #require(JSONSerialization.jsonObject(with: plan.data) as? [String: Any]); json["copyAnyway"] = true
            let raw = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
            #expect(throws: (any Error).self) { try SNESLibrarySyncPlan.load(data: raw, expectedReviewSHA256: BackupManifest.digest(raw), originals: originals) }
        } else {
            #expect(throws: (any Error).self) { try SNESLibrarySyncPlan.prepare(material: material, backup: backup, before: before,
                capacity: fault == "missing-space" ? nil : before.capacity, installation: reference, originals: originals) }
        }
    }
}
