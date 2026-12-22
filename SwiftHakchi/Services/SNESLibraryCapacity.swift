import Foundation
import SwiftHakchiCore

/// A projection, never deletion/copy authority. Inventory must come from a later checked live context.
struct SNESLibraryCapacity: Sendable {
    struct Inventory: Sendable {
        let measuredAt: Date, contextSHA256: String, freeBytes: Int64, blockSize: Int64
        let objects: [String: SNESLibraryObjects.Record]
        let namespaceReady: Bool, descriptionStoreReady: Bool
        init(measuredAt: Date, contextSHA256: String, freeBytes: Int64, blockSize: Int64,
             objects: [String: SNESLibraryObjects.Record], namespaceReady: Bool = false, descriptionStoreReady: Bool = false) {
            self.measuredAt = measuredAt; self.contextSHA256 = contextSHA256; self.freeBytes = freeBytes
            self.blockSize = blockSize; self.objects = objects; self.namespaceReady = namespaceReady; self.descriptionStoreReady = descriptionStoreReady
        }
    }
    let newObjectBytes: Int64, newAllocatedBytes: Int64, neededToCopy: Int64, freeAfterFinishing: Int64
    let reserveBytes: Int64
    let canFit: Bool
    static func project(menu: SNESLibraryMenu, inventory: Inventory?, expectedContext: String, now: Date = Date(),
                        verifiedReclaimableBytes: Int64 = 0) throws -> Self {
        try project(menu: menu, inventory: inventory, expectedContext: expectedContext, now: now,
                    verifiedReclaimableBytes: verifiedReclaimableBytes, moduleCandidate: false)
    }
    static func projectReviewed(menu: SNESLibraryMenu, inventory: Inventory?, expectedContext: String, now: Date = Date(), deviceVersion: UInt16 = 0x6a0c) throws -> Self {
        if menu.description.version == 6 {
            let base = try projectCompatibilityCandidate(menu: menu, inventory: inventory, expectedContext: expectedContext, now: now)
            guard let inventory else { throw SNESLibraryMenu.failure() }
            // Reserve the full optional runtime even if an earlier transfer may
            // already have installed it; the live inventory does not track it.
            guard !menu.usesDirectModulePlayer || SNESHakchiModuleRuntime.directDevices.contains(deviceVersion) else { throw SNESLibraryMenu.failure() }
            let blocks = (Int64(SNESHakchiModuleRuntime.packageBytes(deviceVersion: deviceVersion)) + inventory.blockSize - 1) / inventory.blockSize
            let moduleBytes = blocks * inventory.blockSize
            let needed = base.neededToCopy + moduleBytes
            return .init(newObjectBytes: base.newObjectBytes, newAllocatedBytes: base.newAllocatedBytes + moduleBytes,
                         neededToCopy: needed, freeAfterFinishing: base.freeAfterFinishing - moduleBytes,
                         reserveBytes: base.reserveBytes, canFit: needed <= inventory.freeBytes)
        }
        return try project(menu: menu, inventory: inventory, expectedContext: expectedContext, now: now)
    }
    static func projectCompatibilityCandidate(menu: SNESLibraryMenu, inventory: Inventory?, expectedContext: String,
                                              now: Date = Date()) throws -> Self {
        guard menu.description.version == 6 else { throw SNESLibraryMenu.failure() }
        return try project(menu: menu, inventory: inventory, expectedContext: expectedContext, now: now,
                           verifiedReclaimableBytes: 0, moduleCandidate: true)
    }
    private static func project(menu: SNESLibraryMenu, inventory: Inventory?, expectedContext: String, now: Date,
                                verifiedReclaimableBytes: Int64, moduleCandidate: Bool) throws -> Self {
        try menu.validate()
        guard let live = inventory, SNESDataSnapshotChunk.isDigest(expectedContext), live.contextSHA256 == expectedContext,
              (0...60).contains(now.timeIntervalSince(live.measuredAt)), live.freeBytes >= 0,
              live.freeBytes <= 512 * 1024 * 1024, (512...65536).contains(live.blockSize), live.blockSize.nonzeroBitCount == 1,
              live.objects.count <= 2048, (0...512 * 1024 * 1024).contains(verifiedReclaimableBytes) else {
            throw SNESLibraryCompatibility.failure("Refresh the console connection to check available space.")
        }
        func add(_ a: Int64, _ b: Int64) throws -> Int64 {
            let result = a.addingReportingOverflow(b); guard !result.overflow else { throw SNESLibraryMenu.failure() }; return result.partialValue
        }
        func allocated(_ bytes: Int64) throws -> Int64 {
            guard bytes > 0 else { throw SNESLibraryMenu.failure() }
            let rounded = try add(bytes, live.blockSize - 1) / live.blockSize
            let result = rounded.multipliedReportingOverflow(by: live.blockSize)
            guard !result.overflow else { throw SNESLibraryMenu.failure() }; return result.partialValue
        }
        for (name, record) in live.objects {
            // A previous experimental menu may have left ordinary ROM files
            // in the content-addressed pool; they are inert inventory even
            // when the new menu uses only the stock emulator.
            try record.validate(allowCompatibility: true)
            guard name == record.name else { throw SNESLibraryMenu.failure() }
        }
        guard live.namespaceReady || (live.objects.isEmpty && !live.descriptionStoreReady) else { throw SNESLibraryMenu.failure() }
        var newObjects: Int64 = 0
        for record in menu.objectRecords {
            try record.validate(allowCompatibility: moduleCandidate)
            if let existing = live.objects[record.name] {
                guard existing == record else { throw SNESLibraryMenu.failure() }
            } else { newObjects = try add(newObjects, allocated(Int64(record.byteCount))) }
        }
        let wire = try moduleCandidate ? SNESLibraryStartupScripts.compatibilityCandidateManifest(for: menu) : SNESLibraryStartupScripts.manifest(for: menu)
        var menuBytes = try add(allocated(Int64(menu.manifest.count)), allocated(Int64(wire.count)))
        for file in menu.description.files { menuBytes = try add(menuBytes, allocated(Int64(file.byteCount))) }
        // The new menu/pages directories plus every screen and game/link directory.
        // First use also reserves a possibly missing shared parent, namespace, menus, objects and restore-description roots.
        let directoryBytes = Int64(2 + (live.namespaceReady ? 0 : 4) + (live.descriptionStoreReady ? 0 : 1) + menu.graph.screens.count + menu.description.placements.count) * live.blockSize
        let newBytes = try add(newObjects, add(menuBytes, directoryBytes))
        // Streaming retains only one bounded chunk, never a second archive of the library.
        let reserve: Int64 = 2 * 1024 * 1024
        let needed = try add(newBytes, add(256 * 1024, reserve))
        let final = try add(live.freeBytes - newBytes, verifiedReclaimableBytes)
        guard final <= 512 * 1024 * 1024 else { throw SNESLibraryMenu.failure() }
        return .init(newObjectBytes: newObjects, newAllocatedBytes: newBytes, neededToCopy: needed,
                     freeAfterFinishing: final, reserveBytes: reserve, canFit: needed <= live.freeBytes)
    }
}
