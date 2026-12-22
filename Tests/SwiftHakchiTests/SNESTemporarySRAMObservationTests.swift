import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

struct SNESTemporarySRAMObservationTests {
    @Test func selectsTheSaveNameForTheStagedPlayer() throws {
        let reader = try SNESTemporarySRAMObservation.bundledHelper()
        let current = BackupManifest.digest(reader)
        let previous = SNESTemporarySRAMObservation.legacyHelperSHA256
        let oldOwner = SNESRAMMenuSignalTrialBuilder.ownerSHA256
        let newOwner = SNESHakchiTemporaryDirectLaunch.descriptorTrialOwnerSHA256
        let elf = try ARMRuntimeELF(data: reader)
        #expect(elf.type == 2 && elf.interpreter == nil && elf.dependencies.isEmpty)
        #expect(try SNESTemporarySRAMObservation.readerOption(helperDigest: current, ownerDigest: oldOwner).isEmpty)
        #expect(try SNESTemporarySRAMObservation.readerOption(helperDigest: previous, ownerDigest: oldOwner).isEmpty)
        #expect(try SNESTemporarySRAMObservation.readerOption(helperDigest: current, ownerDigest: newOwner) == " --descriptor-save")
        #expect(try SNESTemporarySRAMObservation.readerOption(helperDigest: current,
            ownerDigest: SNESHakchiTemporaryDirectLaunch.priorDescriptorTrialOwnerSHA256) == " --descriptor-save")
        for (helper, owner) in [(previous, newOwner), (current, "unknown"), ("unknown", oldOwner), ("unknown", newOwner)] {
            #expect(throws: (any Error).self) { try SNESTemporarySRAMObservation.readerOption(helperDigest: helper, ownerDigest: owner) }
        }
    }

    @Test func acceptsOnlyBoundCanonicalObservations() throws {
        let nonce = UUID(), challenge = UUID(), digest = String(repeating: "a", count: 64)
        func frame(_ body: String) -> Data {
            Data("SWIFTHAKCHI_TRIAL_SRAM_OBSERVATION_V1\nNONCE=\(nonce.uuidString)\nCHALLENGE=\(challenge.uuidString)\n\(body)\nEND\n".utf8)
        }
        #expect(try SNESTemporarySRAMObservation.parse(frame("PRESENT=0\nSIZE=0\nSHA256=-"), nonce: nonce, challenge: challenge) == .init(size: 0, sha256: nil))
        #expect(try SNESTemporarySRAMObservation.parse(frame("PRESENT=1\nSIZE=8192\nSHA256=\(digest)"), nonce: nonce, challenge: challenge) == .init(size: 8192, sha256: digest))
        for body in ["PRESENT=1\nSIZE=0\nSHA256=\(digest)", "PRESENT=1\nSIZE=131073\nSHA256=\(digest)",
                     "PRESENT=1\nSIZE=08192\nSHA256=\(digest)", "PRESENT=1\nSIZE=1\nSHA256=-",
                     "PRESENT=0\nSIZE=1\nSHA256=-", "PRESENT=1\nSIZE=1\nSHA256=\(digest.uppercased())"] {
            #expect(throws: (any Error).self) { try SNESTemporarySRAMObservation.parse(frame(body), nonce: nonce, challenge: challenge) }
        }
        #expect(throws: (any Error).self) { try SNESTemporarySRAMObservation.parse(frame("PRESENT=0\nSIZE=0\nSHA256=-"), nonce: UUID(), challenge: challenge) }
        #expect(throws: (any Error).self) { try SNESTemporarySRAMObservation.parse(frame("PRESENT=0\nSIZE=0\nSHA256=-") + Data("extra".utf8), nonce: nonce, challenge: challenge) }
    }
}
