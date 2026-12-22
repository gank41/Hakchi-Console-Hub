import Foundation
import Testing
@testable import SwiftHakchi

private actor StartupProcessCaptureCounter {
    private(set) var calls = 0
    func capture() -> Data {
        calls += 1
        return Data("SNES-PROCESS-V1\nPROC 12 1 clover-mcp\nPROC 25 12 retroarch\nEND\n".utf8)
    }
}
private actor StartupLifecycleCaptureCounter {
    private(set) var calls = 0
    func capture() -> Data {
        calls += 1
        return Data("OWNER_START\nPOWER_READY\nWAIT_BEGIN\nWAIT_DONE\nFAILURE\n".utf8)
    }
}

struct SNESStartupProcessDiagnosticTests {
    private let startup = RecoveryProbeUSBDevice(vendorID: 0x1f3a, productID: 0xefe8,
        deviceVersion: 0x6a05, deviceClass: 0, locationID: 42,
        product: "Swift Hakchi SNES Startup", registryEntryID: 3)
    private let oldTrial = RecoveryProbeUSBDevice(vendorID: 0x1f3a, productID: 0xefe8,
        deviceVersion: 0x6a03, deviceClass: 0, locationID: 42,
        product: "Swift Hakchi SNES Menu Test", registryEntryID: 3)

    @Test func progressCaptureAcceptsOnlyOrderedBoundedTrialStages() async throws {
        let frame = Data("PHASE=1\nPHASE=2\nPHASE=3\n".utf8)
        #expect(try SNESStartupProgressDiagnostic.parse(frame) == [1, 2, 3])
        #expect(try SNESStartupProgressDiagnostic.parse(Data("NONE\n".utf8)) == [])
        let complete = Data((1...12).map { "PHASE=\($0)\n" }.joined().utf8)
        #expect(try SNESStartupProgressDiagnostic.parse(complete) == Array(1...12))
        for bad in ["PHASE=0\n", "PHASE=2\n", "PHASE=1\nPHASE=3\n", "PHASE=01\n", "PHASE=1\nEXTRA\n"] {
            #expect(throws: (any Error).self) { try SNESStartupProgressDiagnostic.parse(Data(bad.utf8)) }
        }
        #expect(try await SNESStartupProgressDiagnostic.capture(devices: [startup]) { _ in frame } == frame)
        await #expect(throws: (any Error).self) {
            try await SNESStartupProgressDiagnostic.capture(devices: [oldTrial]) { _ in frame }
        }
    }

    @Test func childStatusCaptureDistinguishesCleanExitAndSignal() async throws {
        let frame = Data("EXIT=0\n".utf8)
        #expect(try SNESStartupChildStatusDiagnostic.parse(frame) == .exited(0))
        #expect(try SNESStartupChildStatusDiagnostic.parse(Data("SIGNAL=15\n".utf8)) == .signaled(15))
        #expect(try SNESStartupChildStatusDiagnostic.parse(Data("NONE\n".utf8)) == nil)
        for bad in ["EXIT=256\n", "EXIT=00\n", "SIGNAL=0\n", "SIGNAL=128\n", "EXIT=0\nEXTRA\n"] {
            #expect(throws: (any Error).self) { try SNESStartupChildStatusDiagnostic.parse(Data(bad.utf8)) }
        }
        #expect(try await SNESStartupChildStatusDiagnostic.capture(devices: [startup]) { _ in frame } == frame)
        await #expect(throws: (any Error).self) {
            try await SNESStartupChildStatusDiagnostic.capture(devices: [oldTrial]) { _ in frame }
        }
    }

    @Test func lifecycleCaptureOnlyReadsTheTemporaryStartupAndRejectsBadRecords() async throws {
        let counter = StartupLifecycleCaptureCounter()
        let data = try await SNESStartupLifecycleDiagnostic.capture(devices: [startup]) { _ in await counter.capture() }
        #expect(try SNESRAMLifecycleObservation.parse(data).last == "FAILURE")
        for devices in [[], [oldTrial], [startup, startup]] {
            await #expect(throws: (any Error).self) {
                try await SNESStartupLifecycleDiagnostic.capture(devices: devices) { _ in await counter.capture() }
            }
        }
        #expect(await counter.calls == 1)
        await #expect(throws: (any Error).self) {
            try await SNESStartupLifecycleDiagnostic.capture(devices: [startup]) { _ in Data("OWNER_START\nunexpected\n".utf8) }
        }
        #expect(SNESStartupLifecycleDiagnostic.command.contains("/run/swifthakchi/trial-owner-lifecycle"))
    }
    @Test func failureCaptureAcceptsOnlyBoundedTemporaryTrialRecords() async throws {
        let frame = Data("PHASE=8 ERRNO=13\n".utf8)
        let data = try await SNESStartupFailureDiagnostic.capture(devices: [startup]) { _ in frame }
        let parsed = try SNESStartupFailureDiagnostic.parse(data)
        let value = try #require(parsed)
        #expect(value.phase == 8 && value.error == 13)
        #expect(try SNESStartupFailureDiagnostic.parse(Data("NONE\n".utf8)) == nil)
        #expect(try SNESStartupFailureDiagnostic.parse(Data("PHASE=13 ERRNO=5\n".utf8))?.phase == 13)
        for bad in ["PHASE=14 ERRNO=1\n", "PHASE=8 ERRNO=0\n", "PHASE=8 ERRNO=13\nEXTRA\n", "PHASE=08 ERRNO=13\n"] {
            #expect(throws: (any Error).self) { try SNESStartupFailureDiagnostic.parse(Data(bad.utf8)) }
        }
        await #expect(throws: (any Error).self) {
            try await SNESStartupFailureDiagnostic.capture(devices: [oldTrial]) { _ in frame }
        }
    }

    @Test func observesOnlyTheTemporaryStartupAndValidatesTheFrame() async throws {
        let counter = StartupProcessCaptureCounter()
        let data = try await SNESStartupProcessDiagnostic.capture(devices: [startup]) { _ in await counter.capture() }
        #expect(try SNESNativeProcessSnapshot.parse(data).processes.map(\.name) == ["clover-mcp", "retroarch"])
        #expect(await counter.calls == 1)
        for devices in [[], [oldTrial], [startup, startup]] {
            await #expect(throws: (any Error).self) {
                try await SNESStartupProcessDiagnostic.capture(devices: devices) { _ in await counter.capture() }
            }
        }
        #expect(await counter.calls == 1)
        await #expect(throws: (any Error).self) {
            try await SNESStartupProcessDiagnostic.capture(devices: [startup]) { _ in Data("unframed private output".utf8) }
        }
    }

    @Test func hakchiWrapperNamesAreAllowedOnlyForTheOptInSnapshot() throws {
        let frame = Data("SNES-PROCESS-V1\nPROC 12 1 clover-mcp\nPROC 25 12 retroarch-clove\nPROC 26 25 snes9x2010\nPROC 27 26 retroarch\nEND\n".utf8)
        #expect(throws: (any Error).self) { try SNESNativeProcessSnapshot.parse(frame) }
        let snapshot = try SNESNativeProcessSnapshot.parse(frame, allowHakchiTrial: true)
        #expect(snapshot.processes.map(\.name) == ["clover-mcp", "retroarch-clove", "snes9x2010", "retroarch"])
        #expect(SNESNativeProcessSnapshot.commandForHakchiTrial.contains("|retroarch-clove|snes9x2010|"))
        #expect(!SNESNativeProcessSnapshot.command.contains("|retroarch-clove|"))
    }

    @Test func directOwnerIsVisibleOnlyInTheTemporaryStartupDiagnostic() async throws {
        let frame = Data("SNES-PROCESS-V1\nPROC 12 1 clover-mcp\nPROC 25 12 trial-menu-owne\nPROC 27 25 retroarch\nEND\n".utf8)
        #expect(throws: (any Error).self) { try SNESNativeProcessSnapshot.parse(frame) }
        #expect(SNESNativeProcessSnapshot.commandForHakchiTrial.contains("|trial-menu-owne|"))
        let captured = try await SNESStartupProcessDiagnostic.capture(devices: [startup]) { _ in frame }
        let parsed = try SNESNativeProcessSnapshot.parse(captured, allowTemporaryTrial: true, allowHakchiTrial: true)
        #expect(parsed.processes.map(\.name) == ["clover-mcp", "trial-menu-owne", "retroarch"])
    }

    @Test func hakchiTrialAcceptsRepeatedSaveOptionsWithoutRelaxingOrdinarySnapshots() throws {
        let frame = Data("SNES-PROCESS-V1\nPROC 25 1 retroarch-clove\nOPT 25 save-on-quit\nOPT 25 save-on-quit\nEND\n".utf8)
        #expect(throws: (any Error).self) { try SNESNativeProcessSnapshot.parse(frame) }
        let snapshot = try SNESNativeProcessSnapshot.parse(frame, allowHakchiTrial: true)
        #expect(snapshot.processes.first?.options == ["save-on-quit"])
    }

    @Test func rawCaptureStillChecksDeviceAndBoundsItsPrivateOutput() async throws {
        let frame = Data("SNES-PROCESS-V1\nPROC 25 1 retroarch\nEND\n".utf8)
        #expect(try await SNESStartupProcessDiagnostic.captureRaw(devices: [startup]) { _ in frame } == frame)
        await #expect(throws: (any Error).self) {
            try await SNESStartupProcessDiagnostic.captureRaw(devices: [oldTrial]) { _ in frame }
        }
        await #expect(throws: (any Error).self) {
            try await SNESStartupProcessDiagnostic.captureRaw(devices: [startup]) { _ in Data(repeating: 65, count: 65537) }
        }
        await #expect(throws: (any Error).self) {
            try await SNESStartupProcessDiagnostic.captureRaw(devices: [startup]) { _ in Data([0]) }
        }
    }
}
