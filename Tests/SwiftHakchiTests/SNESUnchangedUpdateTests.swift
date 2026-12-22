import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

@Suite(.serialized)
struct SNESUnchangedUpdateTests {
    @Test func resolutionIsExplicitAndTerminal() throws {
        #expect(SNESFirmwareDiagnostic.handles("--check-unchanged-snes-upgrade"))
        let terminal = try #require(SNESFirmwareJournal.Phase(rawValue: "unchangedVerified"))
        #expect(!terminal.unresolved)
        try SNESFirmwareJournal.Phase.uncertain.permits(terminal, direction: .install)
        for phase in [SNESFirmwareJournal.Phase.writeIntent, .preflightVerified, .startupVerified, .menuAccepted] {
            #expect(throws: (any Error).self) { try phase.permits(terminal, direction: .install) }
            #expect(throws: (any Error).self) { try terminal.permits(phase, direction: .install) }
        }
        #expect(throws: (any Error).self) { try SNESFirmwareJournal.Phase.uncertain.permits(terminal, direction: .restore) }
    }
}

extension SNESUnchangedUpdateTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SWIFTHAKCHI_SNES_MENU_PLAYED"] != nil))
    func onlyStableEarlierStartupClosesTheRecord() async throws {
        let root = try testDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (original,operation) = try await menuStartupParentFixture(root)
        let parent = try await original.menuStartupParent()
        let paths = try menuFirmwarePaths(parent.installed)
        try await original.close()
        let inputs = try menuFirmwareInputs()
        let m = try SNESFirmwareMaterial.upgrade(parent: parent, paths: paths, recovery: inputs)
        let g = try SNESFirmwareGuard.prepare(m)
        let prepared = try SNESFirmwareJournal.prepare(material:m,root:operation.deletingLastPathComponent(),guard:g)
        let journal = try SNESFirmwareJournal(operation:prepared.operation,reviewSHA256:prepared.reviewSHA256,material:m,guard:g)
        try await journal.preflightVerified()
        _ = try await journal.beginWrite()
        try await journal.uncertain()
        for fault in ["target","mixed","unstable","none"] {
            let io = SNESFirmwareFakeIO(material:m,fault:fault)
            if fault=="target" {await io.setObserved(m.target)}
            if fault=="mixed" {var data=m.preimage; data[0]^=1; await io.setObserved(data)}
            do {
                let result = try await SNESFirmwareInspection(wait:{}).run(journal:journal,guard:g,inputs:inputs,io:io,resolveUnchangedUpgrade:true)
                #expect(result.classification.rawValue == (fault=="none" ? "preimage":fault))
            } catch { #expect(fault=="unstable") }
            #expect(await io.writes == 0)
            #expect(await io.stages == 0)
            #expect(try await journal.phase() == (fault=="none" ? .unchangedVerified:.uncertain))
        }
        await #expect(throws: (any Error).self) { try await journal.beginWrite() }
        try await journal.close()
        let reopened=try SNESFirmwareJournal(operation:prepared.operation,reviewSHA256:prepared.reviewSHA256,material:m,guard:g)
        #expect(try await reopened.phase() == .unchangedVerified)
        try await reopened.close()
    }
}

extension SNESUnchangedUpdateTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SWIFTHAKCHI_SNES_ACTIVE_PREIMAGE"] != nil), arguments:[false,true])
    func busyLibraryStopsBeforeRecoveryBootAndIntent(_ writing:Bool) async throws {
        let m=try await SNESFirmwareFixtureCache.shared.value(),g=try await SNESFirmwareGuardFixtureCache.shared.value()
        let root=try testDirectory(),lib=try testDirectory()
        defer {try? FileManager.default.removeItem(at:root);try? FileManager.default.removeItem(at:lib)}
        let busy=try RestoreJournalStorage(root:lib)
        defer { try? busy.closeLease() }
        let p=try SNESFirmwareJournal.prepare(material:m,root:root,guard:g)
        let j=try SNESFirmwareJournal(operation:p.operation,reviewSHA256:p.reviewSHA256,material:m,guard:g)
        if writing {try await j.preflightVerified()}
        let base=SNESFirmwareFakeIO(material:m,fault:"none"),shell=SNESFirmwareShellFake(material:m,fault:"none")
        let io=try NativeSNESFirmwareIO(material:m,guard:g,base:base,shell:shell,testLibraryRoot:lib)
        let inputs=try menuFirmwareInputs()
        await #expect(throws:(any Error).self) {
            try await SNESFirmwareTransaction(wait:{}).run(mode:writing ? .write:.preflight,journal:j,guard:g,inputs:inputs,io:io)
        }
        #expect(await base.kernelReads==0)
        #expect(await shell.writeCalls==0)
        #expect(try await j.phase() == .stoppedBeforeWrite)
        try await j.close()
    }
}

extension SNESUnchangedUpdateTests {
    @Test @MainActor func previousMenuCleanupRequiresSpecificReviewAndConfirmation() async throws {
        let root=try testDirectory()
        defer {try? FileManager.default.removeItem(at:root)}
        let good=["--finish-snes-kept-menu",root.path,UUID().uuidString,String(repeating:"a",count:64),"--confirm-previous-copy-only"]
        for index in good.indices.dropFirst() {
            var bad=good
            bad[index]="wrong"
            await #expect(throws:(any Error).self) {
                try await SNESLibrarySyncModel.finishKeptMenuIfRequested(bad, checkHost: { Issue.record("Invalid inputs reached the USB check") })
            }
        }
        await #expect(throws:(any Error).self) {
            try await SNESLibrarySyncModel.finishKeptMenuIfRequested(Array(good.dropLast()))
        }
        let foreign=try await SNESLibrarySyncModel.finishKeptMenuIfRequested(["--other"])
        #expect(foreign == nil)
    }
}
