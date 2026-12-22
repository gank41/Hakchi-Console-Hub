import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

@Suite(.serialized)
struct GenesisWorkflowTests {
    static let frame = """
    HUB_SEGA_1
    3.4.113.29-madmonkey
    console=ttyS0 hakchi-memboot hakchi-shell
    ede443827300aff46995b97bb73c221aba2a1e9a38c710160a2fa28fdaec45b0
    14a1dd7e3dae28339312fc379087c3e37119ce5684286e09a521f8cda318ae62
    MEGA_DRIVE
    11111111111111111111111111111111
    MOUNTS
    rootfs / rootfs rw 0 0
    /dev/mapper/root /newroot squashfs ro 0 0
    END

    """
    static let layout = "mbr::32768 nanda:boot-res:16384 nandb:boot:27136 nandd:rootfs:122880 nande:rootfs_data:262144\nSECTORS\nnande=262144\n"
    @Test func verifiesSegaOnlyAndCrossChecksSize() throws {
        let frame = Self.frame
        let mounts = try GenesisBackup.observation(frame).mounts
        for (old, bad) in [("MEGA_DRIVE","dp-shvc"),("squashfs ro","squashfs rw"),("rootfs /","rootfs /tmp"),
                           ("hakchi-shell","hakchi-install"),("ede4438","0000000"),("END","/dev/nande /newroot/var/lib ext4 ro 0 0\nEND")] {
            #expect(throws: RecoveryProbeError.self) { try GenesisBackup.observation(frame.replacingOccurrences(of: old, with: bad)) }
        }
        let layout = Self.layout
        let source = try GenesisBackup.source(layout, mounts: mounts)
        #expect(source.device == "nande" && source.bytes == 134217728)
        for bad in [layout + "nande=262144\n", layout.replacingOccurrences(of: "boot:", with: "data:"),
                    layout.replacingOccurrences(of: "boot-res:", with: "private:"),
                    layout.replacingOccurrences(of: "rootfs:", with: "other:"),
                    layout.replacingOccurrences(of: "nande=", with: "nandc="),
                    layout.replacingOccurrences(of: "nandd", with: "nand;"),
                    layout.replacingOccurrences(of: "262144", with: "99999999999999")] {
            #expect(throws: RecoveryProbeError.self) { try GenesisBackup.source(bad, mounts: mounts) }
        }
        #expect(throws: RecoveryProbeError.self) { try GenesisBackup.source(layout, mounts: ["/dev/nande /mnt ext4 ro 0 0"]) }
    }

    @Test func stockSegaSystemIsReadOnlyAndDistinctFromTheDataPartition() throws {
        let mount = "/dev/nandd /newroot ext4 ro,noatime,errors=remount-ro,data=ordered 0 0"
        let report = Self.frame.replacingOccurrences(of: "/dev/mapper/root /newroot squashfs ro 0 0", with: mount)
        let observed = try GenesisBackup.observation(report)
        let layout = Self.layout.replacingOccurrences(of: "262144", with: "360448")
        let data = try GenesisBackup.source(layout, mounts: observed.mounts)
        #expect(data.device == "nande" && data.bytes == 184549376)
        #expect(throws: RecoveryProbeError.self) { try GenesisBackup.observation(report.replacingOccurrences(of: "ext4 ro,", with: "ext4 rw,")) }
        #expect(throws: RecoveryProbeError.self) { try GenesisBackup.source(layout, mounts: [mount.replacingOccurrences(of: "nandd", with: "nandc")]) }
        #expect(throws: RecoveryProbeError.self) { try GenesisBackup.source(layout.replacingOccurrences(of: "boot:", with: "rootfs:"), mounts: observed.mounts) }
    }

    @Test func startupUsesOnlyTheConfirmedBootArea() async throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let mounts = ["/dev/nandd /newroot ext4 ro,noatime,errors=remount-ro,data=ordered 0 0"]
        let layout = "mbr::32768 nanda:boot-res:16384 nandb:env:4096 nandc:boot:16384 nandd:rootfs:389120 nande:rootfs_data:360448 nandf:misc:8192 nandg:UDISK:103936\n\nSECTORS\nnanda=16384\nnandb=4096\nnandc=16384\nnandd=389120\nnande=360448\nnandf=8192\nnandg=103936\n"
        let startup = try GenesisBackup.source(layout, mounts: mounts, part: .startup)
        #expect(startup.device == "nandc" && startup.bytes == 8_388_608)
        for bad in ["boot:16384", "nandc=", "rootfs_data:", "nandc:boot:", "boot-res:"] {
            #expect(throws: RecoveryProbeError.self) {
                try GenesisBackup.source(layout.replacingOccurrences(of: bad, with: "invalid"), mounts: mounts, part: .startup)
            }
        }
        #expect(throws: RecoveryProbeError.self) { try GenesisBackup.source(layout, mounts: mounts + ["/dev/nandc /tmp ext4 ro 0 0"], part: .startup) }
        let data = Data(repeating: 8, count: startup.bytes)
        let result = try await GenesisBackup.save(root: root, bytes: startup.bytes, part: .startup, digest: {
            BackupManifest.digest(data)
        }, read: { start, count in data.subdata(in: (start*512)..<((start+count)*512)) }, progress: { _ in })
        #expect(try GenesisBackup.verify(result).format == "sega-mini-boot-1")
        #expect(try Data(contentsOf: result.appendingPathComponent("boot.img")) == data)
        #expect(!FileManager.default.fileExists(atPath: result.appendingPathComponent("data.img").path))
        // A receipt for the other kind of copy cannot validate the startup file.
        let record = result.appendingPathComponent("backup.json")
        let receipt = try GenesisBackup.verify(result)
        let wrongType = GenesisBackup.Receipt(format: "sega-mini-data-1", bytes: receipt.bytes, sha256: receipt.sha256)
        try JSONEncoder().encode(wrongType).write(to: record)
        #expect(throws: Error.self) { try GenesisBackup.verify(result) }
        try JSONEncoder().encode(receipt).write(to: record)
        try Data([8]).write(to: result.appendingPathComponent("boot.img"))
        #expect(throws: RecoveryProbeError.self) { try GenesisBackup.verify(result) }
    }

    @Test func oneSessionCanSaveBothWithoutLosingAnEarlierCopy() async throws {
        let data = URL(fileURLWithPath: "/sample/data")
        let startup = URL(fileURLWithPath: "/sample/startup")
        for choice in [GenesisBackup.Selection.data, .startup, .both] {
            let folders = try await GenesisBackup.captureParts(choice) { $0 == .data ? data : startup }
            let expected = choice == .both ? [data, startup] : [choice == .data ? data : startup]
            #expect(folders == expected)
        }
        do {
            _ = try await GenesisBackup.captureParts(.both) { part in
                guard part == .data else { throw GenesisBackup.layoutError }
                return data
            }
            Issue.record("A partial backup must not report complete success.")
        } catch let failure as GenesisBackup.PartialBackup {
            #expect(failure.dataFolder == data)
        }
        await #expect(throws: RecoveryProbeError.self) {
            try await GenesisBackup.captureParts(.both) { _ in throw GenesisBackup.identityError }
        }
    }

    @Test func backupReadbackAndFailedCopyDoNotOverwriteTheGoodCopy() async throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data(repeating: 0x27, count: 4 * 1024 * 1024) + Data(repeating: 0x42, count: 512)
        let digest = BackupManifest.digest(bytes)
        let folder = try await GenesisBackup.save(root: root, bytes: bytes.count, digest: { digest }, read: { sector, count in
            bytes.subdata(in: sector * 512..<(sector + count) * 512)
        }, progress: { _ in })
        #expect(try GenesisBackup.verify(folder).sha256 == digest)
        for length in [0, 1] {
            await #expect(throws: RecoveryProbeError.self) {
                try await GenesisBackup.save(root: root, bytes: bytes.count, digest: { digest }, read: { _, count in
                    Data(repeating: 0, count: count * 512 - length)
                }, progress: { _ in })
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [folder.lastPathComponent])
        #expect(try GenesisBackup.verify(folder).sha256 == digest)
        try Data(repeating: 0, count: bytes.count).write(to: folder.appendingPathComponent("data.img"))
        #expect(throws: RecoveryProbeError.self) { try GenesisBackup.verify(folder) }
    }

    @MainActor @Test func offlineSetupAndSyncHaveSeparateEntryPoints() async throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let config = AppConfig(); config.workspacePath = root.path; config.lastConsoleType = .megaDrive
        let app = AppState(startDeviceMonitoring: false, deviceManager: DeviceManager(),
                           gameManager: GameManagerService(config: config), config: config, saveConfiguration: {})
        #expect(app.canRequestSync && !app.canReviewLibrarySync)
        await app.syncGames()
        #expect(app.showGenesisSetup && app.genesisSyncRequested && app.isPreparingSync)
        #expect(!app.showLegacyFullSync && !app.showSNESLibrarySync && !app.canRequestSync)
        app.showGenesisSetup = false
        app.isPreparingSync = false
        app.reviewGenesis()
        #expect(app.showGenesisSetup && !app.genesisSyncRequested)
    }

    @MainActor @Test func importExportRepeatUpdateAndProtectForeignFiles() async throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let config = AppConfig(); config.workspacePath = root.path; config.lastConsoleType = .megaDrive
        let manager = GameManagerService(config: config)
        let source = root.appendingPathComponent("Sample Game.bin")
        var data = Data(repeating: 0, count: 65536)
        data.replaceSubrange(256..<260, with: "SEGA".utf8)
        try data.write(to: source)
        _ = try await manager.importROMsResponsive(urls: [source], consoleType: .megaDrive,
            reviewIncluded: { _ in .keepCopies }, progress: { _, _ in })
        var game = try #require(manager.games.first)
        game.isSelected = true
        game.name = "Sample [Cheat Code]"
        game.publisher = "Publisher\nExec=ignored"
        var other = game
        other.consoleType = .snesUsa
        var skipped = game
        skipped.isSelected = false
        let drive = root.appendingPathComponent("Drive")
        let fm = FileManager.default
        try fm.createDirectory(at: drive, withIntermediateDirectories: false)
        let first = try await GenesisUSBMenu.sync(games: [game, other, skipped], root: drive, region: .usa)
        let code = "CLV-G-" + game.code.suffix(5)
        let folder = first.folder.appendingPathComponent("000/\(code)")
        #expect(first.folder.path == drive.appendingPathComponent("hakchi/games/md-usa").path)
        #expect(try Data(contentsOf: folder.appendingPathComponent(code + ".md")) == data)
        let text = try String(contentsOf: folder.appendingPathComponent(code + ".desktop"), encoding: .utf8)
        #expect(text.contains("Name=Sample [Cheat Code]"))
        #expect(text.contains("Exec=/bin/m2engage /var/games/\(code)/\(code).md"))
        #expect(text.components(separatedBy: "\nExec=").count == 2)
        #expect(!text.contains(root.path))
        try Data([1,2]).write(to: folder.appendingPathComponent(".DS_Store"))
        let repeatCopy = try await GenesisUSBMenu.sync(games: [game], root: drive, region: .usa)
        #expect(repeatCopy.unchanged && repeatCopy.previous == nil)
        let oldReceipt = try GenesisUSBMenu.verified(first.folder, region: .usa)
        let cancelled = Task {
            try await GenesisUSBMenu.sync(games: [game], root: drive, region: .usa) { index, _ in
                if index == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try GenesisUSBMenu.verified(first.folder, region: .usa) == oldReceipt)
        game.name = "New title"
        let updated = try await GenesisUSBMenu.sync(games: [game], root: drive, region: .usa)
        #expect(updated.folder == first.folder)
        let previous = try #require(updated.previous)
        #expect(try Data(contentsOf: previous.appendingPathComponent("000/\(code)/.DS_Store")) == Data([1,2]))
        _ = try GenesisUSBMenu.verified(previous, region: .usa)
        let stranger = folder.appendingPathComponent("foreign.sav")
        try Data([42]).write(to: stranger)
        await #expect(throws: RecoveryProbeError.self) { try await GenesisUSBMenu.sync(games: [game], root: drive, region: .usa) }
        #expect(try Data(contentsOf: stranger) == Data([42]))
        game.commandLine = "/bin/unexpected /var/games/\(game.code)/Sample.bin"
        #expect(throws: SyncPlanError.self) { try GenesisUSBMenu.package(game, index: 0) }
        let external = root.appendingPathComponent("External")
        try fm.createDirectory(at: external, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: external.appendingPathComponent("hakchi"), withDestinationURL: drive)
        await #expect(throws: RecoveryProbeError.self) { try await GenesisUSBMenu.sync(games: [game], root: external, region: .europe) }
        #expect(!fm.fileExists(atPath: drive.appendingPathComponent("games").path))
    }
}
