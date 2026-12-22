import CryptoKit
import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

struct SNESDirectSavePairTests {
    // Produced by hc_direct_pair_encode with game CLV-U-ABCDE, ROM SHA-256
    // of "abc", a historical session, SRAM "save" and clock "clock".
    private let fixture = Data(base64Encoded: "SENTUFYxAABIQ0xSRVExAENMVi1VLUFCQ0RFYmE3ODE2YmY4ZjAxY2ZlYTQxNDE0MGRlNWRhZTIyMjNiMDAzNjFhMzk2MTc3YTljYjQxMGZmNjFmMjAwMTVhZAcAAAAAAAAAAAAAAAAAAAAEAAAAAAAAADFmNTkxYTI4ZWQ1N2JjOWNjZWUzODlhODQ2ODk5MTg3OGJlNDgxZmRkMWFiZmZlM2I0MGY1MmNhZTJkZWIwZTcEAAAABQAAABUP1a2rj1nLrXbDRg8QLVXjC+DCRs162QQYORXtigtnc2F2ZWNsb2Nr")!
    private let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    private func parse(_ bytes: Data, game: String = "CLV-U-ABCDE", digest: String? = nil) throws -> SNESDirectSavePair {
        try SNESDirectSavePair.decode(bytes, game: game, romSHA256: digest ?? self.digest)
    }

    @Test func readsCEncodedPairForTheSelectedGame() throws {
        let pair = try parse(fixture)
        #expect(pair.sram == Data("save".utf8))
        #expect(pair.clock == Data("clock".utf8))
        #expect(pair.session == Data([7] + Array(repeating: 0, count: 15)))
        #expect(pair.epoch == 4)
        if let path = ProcessInfo.processInfo.environment["HC_DIRECT_PAIR_FIXTURE"] {
            let generated = try Data(contentsOf: URL(fileURLWithPath: path))
            #expect(generated == fixture)
            #expect(try parse(generated).sram == Data("save".utf8))
            let sramOnly = try parse(Data(contentsOf: URL(fileURLWithPath: path + ".sram")))
            #expect(sramOnly.sram == Data("save".utf8) && sramOnly.clock.isEmpty)
            let clockOnly = try parse(Data(contentsOf: URL(fileURLWithPath: path + ".clock")))
            #expect(clockOnly.sram.isEmpty && clockOnly.clock == Data("clock".utf8))
            let maximum = try parse(Data(contentsOf: URL(fileURLWithPath: path + ".maximum")))
            #expect(maximum.sram == Data(repeating: 0, count: 131_072))
            #expect(maximum.clock == Data(repeating: 0, count: 131_072))
        }
        // Data slices may retain non-zero indices.
        var padded = Data([0x77]); padded.append(fixture)
        #expect(try parse(padded.dropFirst()).clock == Data("clock".utf8))
    }

    @Test func refusesCorruptOrOtherGamesSaves() throws {
        #expect(throws: (any Error).self) { try parse(fixture, game: "CLV-U-00000") }
        #expect(throws: (any Error).self) { try parse(fixture, digest: String(repeating: "0", count: 64)) }
        #expect(throws: (any Error).self) { try parse(Data(fixture.dropLast())) }
        #expect(throws: (any Error).self) { try parse(fixture + Data([0])) }
        for offset in [0, 8, 19, 83, 115, 179, 187, 219] {
            var changed = fixture; changed[offset] ^= 1
            #expect(throws: (any Error).self) { try parse(changed) }
        }
        // A valid checksum does not make an invalid historical session valid.
        for range in [91..<107, 107..<115] {
            var changed = fixture; changed.replaceSubrange(range, with: repeatElement(UInt8(0), count: range.count))
            let checksum = SHA256.hash(data: changed.prefix(187) + changed.dropFirst(219))
            changed.replaceSubrange(187..<219, with: Data(checksum))
            #expect(throws: (any Error).self) { try parse(changed) }
        }
        // Even if the checksum is recomputed, a different core or impossible
        // region length must never be accepted as this player's save.
        for offset in [115, 179, 183] {
            var changed = fixture; changed[offset] ^= 0x80
            let checksum = SHA256.hash(data: changed.prefix(187) + changed.dropFirst(219))
            changed.replaceSubrange(187..<219, with: Data(checksum))
            #expect(throws: (any Error).self) { try parse(changed) }
        }
    }

    @Test func matchesTheAppsReviewedGameAndRejectsChangedROM() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("CLV-U-ABCDE", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = dir.appendingPathComponent("game.sfc")
        try Data("abc".utf8).write(to: file)
        var game = Game(code: "CLV-U-ABCDE", desktopContent: "Name=Game\n", consoleType: .snesUsa, source: .local)
        game.romPath = dir.path
        let source = try SNESLibraryROMSource.capture(directory: dir, filename: "game.sfc").0
        let request = try SNESCompatibilityLaunchRequest.prepare(game: game, source: source,
            session: Data([9] + Array(repeating: 0, count: 15)), epoch: 8)
        #expect(try SNESDirectSavePair.decode(fixture, matching: request).clock == Data("clock".utf8))
        for offset in [0, 8, 19, 83, 99] {
            var frame = request.frame
            if offset == 83 { frame.replaceSubrange(83..<99, with: Data(repeating: 0, count: 16)) }
            else if offset == 99 { frame.replaceSubrange(99..<107, with: Data(repeating: 0, count: 8)) }
            else { frame[offset] ^= 1 }
            let invalid = SNESCompatibilityLaunchRequest(frame: frame, source: source)
            #expect(throws: (any Error).self) { try SNESDirectSavePair.decode(fixture, matching: invalid) }
        }
        try Data("changed".utf8).write(to: file)
        #expect(throws: (any Error).self) { try SNESDirectSavePair.decode(fixture, matching: request) }
    }
}
