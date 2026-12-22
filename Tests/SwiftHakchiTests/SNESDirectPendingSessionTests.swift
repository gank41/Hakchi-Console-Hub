import CryptoKit
import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

private actor PendingRecordProbe {
    private let frames: [Data]
    private let failAt: Int?
    private(set) var next = 0
    private(set) var checks = 0
    init(_ frames: [Data], failAt: Int? = nil) { self.frames = frames; self.failAt = failAt }
    func validate() throws { checks += 1; if checks == failAt { throw CocoaError(.userCancelled) } }
    func read() -> Data { defer { next += 1 }; return frames[min(next, frames.count - 1)] }
}

struct SNESDirectPendingSessionTests {
    @Test func noPendingRecordDoesNotPromiseSavedProgress() async throws {
        for version in [UInt16(0x6a0e), UInt16(0x6a0f)] {
            let message = try await SNESDirectPendingInventory.observed([]).report(for: "Example", playerVersion: version) { _ in
                Issue.record("No session should be read when the list is empty")
            }
            #expect(message.contains("no unfinished save record"))
            #expect(message.contains("can’t confirm"))
            #expect(message.contains("RESET"))
            #expect(message.contains("save slot"))
        }
    }

    @Test func syncReviewVerifiesOnlyOneCompleteRecord() async throws {
        let complete = SNESDirectPendingInventory.Entry(workspace: workspace, recordBytes: 163, unsafeEntry: false)
        let incomplete = SNESDirectPendingInventory.Entry(workspace: workspace, recordBytes: 12, unsafeEntry: false)
        let unsafe = SNESDirectPendingInventory.Entry(workspace: workspace, recordBytes: nil, unsafeEntry: true)
        let reports: [(SNESDirectPendingInventory, String)] = [
            (.unknown, "no compatibility save folder available"),
            (.observed([]), "no unfinished save record"),
            (.observed([incomplete]), "incomplete or unreadable"),
            (.observed([unsafe]), "incomplete or unreadable"),
            (.observed([incomplete, complete]), "2 unfinished save records")
        ]
        for (inventory, expected) in reports {
            let message = try await inventory.report(for: "Zelda") { _ in throw CocoaError(.fileReadCorruptFile) }
            #expect(message.contains("Zelda") && message.contains(expected))
        }
        let one = SNESDirectPendingInventory.observed([complete])
        var checked = [String]()
        let message = try await one.report(for: "Zelda") { checked.append($0) }
        #expect(checked == [workspace] && message.contains("matches this game file"))
        let previous = try await one.report(for: "Zelda", playerVersion: 0x6a0e) { _ in }
        let updated = try await one.report(for: "Zelda", playerVersion: 0x6a0f) { _ in }
        #expect(previous.contains("Update the compatibility player") && !previous.contains("Open the game once"))
        #expect(updated.contains("first save") && updated.contains("complete copy") && !updated.contains("Update the compatibility player"))
        #expect(updated.contains("later save") && updated.contains("both copies"))
        #expect(updated.contains("Open the game once") && updated.contains("stop"))
        #expect(!previous.contains("later save") && !message.contains("Open the game once"))
        let unsafeRecord = SNESDirectPendingInventory.observed([unsafe])
        let unsafeMessage = try await unsafeRecord.report(for: "Zelda", playerVersion: 0x6a0f) { _ in throw CocoaError(.fileReadCorruptFile) }
        #expect(!unsafeMessage.contains("Open the game once"))
        await #expect(throws: CocoaError.self) {
            _ = try await one.report(for: "Zelda") { _ in throw CocoaError(.fileReadCorruptFile) }
        }
        let phase = SNESLibraryWorkflowPhase.checkingGameSave
        #expect(phase.isBusy && !phase.canEdit && phase.action == nil && phase.syncStep == nil)
    }

    // Produced by the C session writer with a synthetic ROM, historical
    // session and nonce. This metadata is not proof that any save is usable.
    private let fixture = Data(base64Encoded: "SENQRU5EMQBIQ0xSRVExAENMVi1VLUEwMDAxYmE3ODE2YmY4ZjAxY2ZlYTQxNDE0MGRlNWRhZTIyMjNiMDAzNjFhMzk2MTc3YTljYjQxMGZmNjFmMjAwMTVhZAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAABEAAAAAAAAAAAAAAAAAAAAs9K8/t41Vcxk2J+/v4sfAVa4/47tooSaWpOUoMwgUDQ==")!
    private let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private let workspace = "pending-11000000000000000000000000000000"

    private func parse(_ data: Data, workspace: String? = nil, game: String = "CLV-U-A0001", digest: String? = nil) throws -> SNESDirectPendingSession {
        try SNESDirectPendingSession.decode(data, workspace: workspace ?? self.workspace, game: game, romSHA256: digest ?? self.digest)
    }

    @Test func readsCSessionRecordForTheSelectedGame() throws {
        let helper = try SNESDirectRecoveryHelper.bundled()
        #expect(helper.count == 61_476)
        try SNESDirectRecoveryHelper.validate(helper)
        var changedHelper = helper; changedHelper[changedHelper.startIndex] ^= 1
        #expect(throws: (any Error).self) { try SNESDirectRecoveryHelper.validate(changedHelper) }
        let record = try parse(fixture)
        #expect(record.session == Data([1] + Array(repeating: 0, count: 15)))
        #expect(record.nonce == Data([0x11] + Array(repeating: 0, count: 15)))
        #expect(record.epoch == 1)
        if let path = ProcessInfo.processInfo.environment["HC_DIRECT_PENDING_FIXTURE"] {
            let generated = try Data(contentsOf: URL(fileURLWithPath: path))
            #expect(generated == fixture)
            #expect(try parse(generated) == record)
        }
        var padded = Data([0x77]); padded.append(fixture)
        #expect(try parse(padded.dropFirst()) == record)
    }

    @Test func readsBoundedPendingInventory() throws {
        let first = "pending-11000000000000000000000000000000"
        let second = "pending-13000000000000000000000000000000"
        var frame = Data("HCDPIN1\0".utf8) + Data([2, 0])
        frame.append(contentsOf: first.utf8); frame.append(contentsOf: [1, 163, 0])
        frame.append(contentsOf: second.utf8); frame.append(contentsOf: [0, 0, 0])
        let inventory = try SNESDirectPendingInventory.decode(frame)
        if let path = ProcessInfo.processInfo.environment["HC_DIRECT_PENDING_LIST_FIXTURE"] {
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == frame)
        }
        guard case let .observed(entries) = inventory else { Issue.record("Expected an observed inventory"); return }
        #expect(entries.count == 2 && entries[0].workspace == first)
        let unknown = try SNESDirectPendingInventory.decode(Data("HCDPIN1\0".utf8) + Data([255, 255]))
        #expect(unknown == .unknown)
        #expect(entries[0].recordBytes == 163 && entries[1].recordBytes == nil)
        var damaged = frame; damaged[8] = 3
        damaged.append(contentsOf: "pending-15000000000000000000000000000000".utf8); damaged.append(contentsOf: [2, 0, 0])
        let damagedInventory = try SNESDirectPendingInventory.decode(damaged)
        guard case let .observed(damagedEntries) = damagedInventory else { Issue.record("Expected damaged entries"); return }
        #expect(damagedEntries[2].unsafeEntry && damagedEntries[2].recordBytes == nil)
        for offset in [0, 8, 10, 50, 51, 93] {
            var invalid = frame; invalid[offset] = 255
            #expect(throws: (any Error).self) { try SNESDirectPendingInventory.decode(invalid) }
        }
        #expect(throws: (any Error).self) { try SNESDirectPendingInventory.decode(frame + Data([0])) }
        var duplicate = frame; duplicate.replaceSubrange(53..<93, with: first.utf8)
        #expect(throws: (any Error).self) { try SNESDirectPendingInventory.decode(duplicate) }
    }

    @Test func refusesCorruptionOtherGamesAndMismatchedWorkspace() throws {
        #expect(throws: (any Error).self) { try parse(Data(fixture.dropLast())) }
        #expect(throws: (any Error).self) { try parse(fixture + Data([0])) }
        #expect(throws: (any Error).self) { try parse(fixture, game: "CLV-U-A0002") }
        #expect(throws: (any Error).self) { try parse(fixture, digest: String(repeating: "0", count: 64)) }
        for name in ["pending-12000000000000000000000000000000", "pending-11000000000000000000000000000000/extra", "PENDING-11000000000000000000000000000000"] {
            #expect(throws: (any Error).self) { try parse(fixture, workspace: name) }
        }
        for offset in [0, 8, 16, 27, 91, 107, 115, 131] {
            var changed = fixture; changed[offset] ^= 1
            #expect(throws: (any Error).self) { try parse(changed) }
        }
        // A freshly computed checksum is still not proof of a valid session.
        for range in [91..<107, 107..<115, 115..<131] {
            var changed = fixture; changed.replaceSubrange(range, with: repeatElement(UInt8(0), count: range.count))
            changed.replaceSubrange(131..<163, with: Data(SHA256.hash(data: changed.prefix(131))))
            #expect(throws: (any Error).self) { try parse(changed) }
        }
    }

    @Test func checksReviewedROMAndAcceptsAnOlderSession() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("CLV-U-A0001", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = dir.appendingPathComponent("game.sfc")
        try Data("abc".utf8).write(to: file)
        var game = Game(code: "CLV-U-A0001", desktopContent: "Name=Game\n", consoleType: .snesUsa, source: .local)
        game.romPath = dir.path
        let source = try SNESLibraryROMSource.capture(directory: dir, filename: "game.sfc").0
        let request = try SNESCompatibilityLaunchRequest.prepare(game: game, source: source,
            session: Data([9] + Array(repeating: 0, count: 15)), epoch: 8)
        #expect(try SNESDirectPendingSession.decode(fixture, workspace: workspace, matching: request).epoch == 1)
        let helperDigest = SNESDirectRecoveryHelper.sha256
        let command = try SNESDirectPendingCommand.prepare(request: request, workspace: workspace, helperSHA256: helperDigest)
        let listCommand = try SNESDirectPendingCommand.prepareList(request: request, helperSHA256: helperDigest)
        #expect(listCommand.input == request.frame && listCommand.command.contains("head -c 107") && listCommand.command.contains("--list-pending"))
        #expect(command.input == request.frame + Data(workspace.utf8))
        #expect(command.command.contains("--observe-pending") && !command.command.contains(workspace))
        #expect(command.command.contains("exec 9<\"$P\""))
        #expect(command.command.contains("sha256sum \"/proc/self/fd/9\""))
        #expect(command.command.contains("| /proc/self/fd/9 --observe-pending"))
        for invalid in ["pending-00000000000000000000000000000000", "pending-11;echo evil", "pending-11000000000000000000000000000000/other"] {
            #expect(throws: (any Error).self) { try SNESDirectPendingCommand.prepare(request: request, workspace: invalid, helperSHA256: helperDigest) }
        }
        #expect(throws: (any Error).self) { try SNESDirectPendingCommand.prepare(request: request, workspace: workspace, helperSHA256: "bad") }
        #expect(throws: (any Error).self) { try SNESDirectPendingCommand.prepare(request: request, workspace: workspace, helperSHA256: String(repeating: "a", count: 64)) }
        var listFrame = Data("HCDPIN1\0".utf8) + Data([1, 0]); listFrame.append(contentsOf: workspace.utf8); listFrame.append(contentsOf: [1, 163, 0])
        let stableList = PendingRecordProbe([listFrame, listFrame])
        let listed = try await SNESDirectPendingInventory.capture(matching: request,
            validate: { try await stableList.validate() }, read: { await stableList.read() })
        guard case let .observed(listedEntries) = listed else { Issue.record("Expected an observed inventory"); return }
        #expect(listedEntries.count == 1 && listedEntries[0].workspace == workspace)
        var alteredList = listFrame; alteredList[50] = 0; alteredList[51] = 0
        let changingList = PendingRecordProbe([listFrame, alteredList])
        await #expect(throws: (any Error).self) {
            try await SNESDirectPendingInventory.capture(matching: request,
                validate: { try await changingList.validate() }, read: { await changingList.read() })
        }
        let stable = PendingRecordProbe([fixture, fixture])
        let captured = try await SNESDirectPendingSession.capture(workspace: workspace, matching: request,
            validate: { try await stable.validate() }, read: { await stable.read() })
        let checkCount = await stable.checks
        #expect(captured.epoch == 1 && checkCount >= 3)
        var changedRecord = fixture; changedRecord[131] ^= 1
        let changing = PendingRecordProbe([fixture, changedRecord])
        await #expect(throws: (any Error).self) {
            try await SNESDirectPendingSession.capture(workspace: workspace, matching: request,
                validate: { try await changing.validate() }, read: { await changing.read() })
        }
        let blocked = PendingRecordProbe([fixture])
        await #expect(throws: (any Error).self) {
            try await SNESDirectPendingSession.capture(workspace: workspace, matching: request,
                validate: { throw CocoaError(.userCancelled) }, read: { await blocked.read() })
        }
        let readCount = await blocked.next
        #expect(readCount == 0)
        let disconnected = PendingRecordProbe([fixture, fixture], failAt: 4)
        await #expect(throws: (any Error).self) {
            try await SNESDirectPendingSession.capture(workspace: workspace, matching: request,
                validate: { try await disconnected.validate() }, read: { await disconnected.read() })
        }
        let finalChecks = await disconnected.checks
        #expect(finalChecks == 4)
        let oversized = PendingRecordProbe([fixture + Data([0])])
        await #expect(throws: (any Error).self) {
            try await SNESDirectPendingSession.capture(workspace: workspace, matching: request,
                validate: { try await oversized.validate() }, read: { await oversized.read() })
        }
        for offset in [0, 8, 19, 83, 99] {
            var frame = request.frame
            if offset == 83 { frame.replaceSubrange(83..<99, with: Data(repeating: 0, count: 16)) }
            else if offset == 99 { frame.replaceSubrange(99..<107, with: Data(repeating: 0, count: 8)) }
            else { frame[offset] ^= 1 }
            let invalid = SNESCompatibilityLaunchRequest(frame: frame, source: source)
            #expect(throws: (any Error).self) { try SNESDirectPendingSession.decode(fixture, workspace: workspace, matching: invalid) }
        }
        try Data("changed".utf8).write(to: file)
        #expect(throws: (any Error).self) { try SNESDirectPendingSession.decode(fixture, workspace: workspace, matching: request) }
    }
}
