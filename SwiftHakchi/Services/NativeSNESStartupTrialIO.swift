import Foundation
import USBBridge

actor SNESStartupTrialUSBTransport: LegacyUSBTransport {
    private let expected: RecoveryProbeUSBDevice
    private var device: OpaquePointer?
    init(expected: RecoveryProbeUSBDevice) { self.expected = expected }
    func open() throws {
        try Task.checkCancellation(); guard device == nil else { throw LegacyInspectionError.busy }
        var identity = try SNESStartupTrialUSBPolicy.nativeIdentity(expected), error = HAKCHI_USB_OK
        let opened = SNESStartupTrialUSBPolicy.product.withCString { hakchi_usb_open_passive_bound(&identity, $0, &error) }
        guard let opened else { throw LegacyInspectionError.usb(Int(error.rawValue)) }
        device = opened
    }
    func packetSize() throws -> Int { guard let device else { throw LegacyInspectionError.disconnected }; return Int(hakchi_usb_get_packet_size_in(device)) }
    func close() { if let device { hakchi_usb_close(device) }; device = nil }
    func write(_ bytes: Data, timeoutMilliseconds: Int) throws {
        guard let device, (1...65539).contains(bytes.count), timeoutMilliseconds > 0 else { throw LegacyInspectionError.invalidResponse }
        let count = bytes.withUnsafeBytes { hakchi_usb_bulk_write(device, 1, $0.bindMemory(to: UInt8.self).baseAddress, Int32(bytes.count), Int32(timeoutMilliseconds)) }
        guard count == bytes.count else { throw LegacyInspectionError.usb(Int(count)) }
    }
    func read(maximumBytes: Int, timeoutMilliseconds: Int) throws -> Data {
        guard let device, (1...65540).contains(maximumBytes), timeoutMilliseconds > 0 else { throw LegacyInspectionError.invalidResponse }
        var bytes = Data(count: maximumBytes)
        let count = bytes.withUnsafeMutableBytes { hakchi_usb_bulk_read(device, 0x81, $0.bindMemory(to: UInt8.self).baseAddress, Int32(maximumBytes), Int32(timeoutMilliseconds)) }
        if count == HAKCHI_USB_ERROR_TIMEOUT.rawValue { return Data() }
        guard count >= 0, count <= maximumBytes else { throw LegacyInspectionError.usb(Int(count)) }
        bytes.count = Int(count); return bytes
    }
}
actor NativeSNESStartupTrialIO:SNESStartupTrialIO {
    private let trial:PreparedSNESStartupTrial
    private var client:LegacyInspectionClient?
    private var connectedDevice:RecoveryProbeUSBDevice?
    init(trial:PreparedSNESStartupTrial){self.trial=trial}
    func inventory()throws->[RecoveryProbeUSBDevice] {try Task.checkCancellation();return try RecoveryProbeUSBRegistry.inventory()}
    func boot(expected:RecoveryProbeUSBDevice, validateInputs:@escaping @Sendable () throws -> Void) async throws {
        try trial.validateCurrent()
        let fel=FELService(makeSession:{IOKitFELSessionTransport(expected:expected)})
        try await fel.memboot(startupTrial:trial,progress:{status,_ in writeRecoveryProgress(status)},validateInputs:validateInputs)
    }
    func connect(expected:RecoveryProbeUSBDevice) async throws {
        try trial.validateCurrent();_=try SNESStartupTrialUSBPolicy.nativeIdentity(expected)
        guard expected.deviceVersion == (try SNESStartupTrialExpectation.checked(trial).deviceVersion) else {throw SNESRuntimeBinding.failure()}
        let next=LegacyInspectionClient(transport:SNESStartupTrialUSBTransport(expected:expected),maximumOutputBytes:16384,retainIncompleteOutput:true)
        client=next;try await next.connect(timeoutMilliseconds:10000);connectedDevice=expected
    }
    func report(challenge:UUID) async throws -> Data {
        try trial.validateCurrent();guard let client else {throw LegacyInspectionError.disconnected}
        do {
            let result=try await client.readSNESStartupTrial(trial,challenge:challenge)
            try trial.validateCurrent()
            guard result.succeeded,result.stdoutData.count<=16384 else {throw SNESStartupTrialReadFailure(raw:Data(result.stdoutData.prefix(16384)))}
            return result.stdoutData
        } catch {
            if error is CancellationError || Task.isCancelled {throw CancellationError()}
            if let failure=error as? SNESStartupTrialReadFailure {throw failure}
            let partial=await client.incompleteOutput()
            throw SNESStartupTrialReadFailure(raw:Data(partial.stdout.prefix(16384)))
        }
    }
    func stageHakchiModule(started: SNESStartupTrialResult, archive: Data) async throws {
        try trial.validateCurrent(); _ = try started.checkedExport(trial: trial)
        guard let client, let device = connectedDevice, device == started.after,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let id = UUID(), observation = try await client.readSNESStartupTrial(trial, challenge: id)
        let expected = try SNESStartupTrialExpectation.checked(trial)
        guard observation.succeeded, observation.stderr.isEmpty else { throw SNESRuntimeBinding.failure() }
        let live = try SNESStartupTrialReport(observation.stdoutData, expected: expected, challenge: id)
        let previous = try SNESStartupTrialReport(started.reports[1], expected: expected, challenge: started.challenges[1])
        guard live.mcpPID == previous.mcpPID, live.daemonPID == previous.daemonPID,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        try await client.stageSNESTemporaryHakchiModule(trial: trial, started: started, archive: archive, challenge: UUID())
        try trial.validateCurrent(); guard try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let finalID = UUID(), finalResult = try await client.readSNESStartupTrial(trial, challenge: finalID)
        guard finalResult.succeeded, finalResult.stderr.isEmpty else { throw SNESRuntimeBinding.failure() }
        let final = try SNESStartupTrialReport(finalResult.stdoutData, expected: expected, challenge: finalID)
        guard final.mcpPID == live.mcpPID, final.daemonPID == live.daemonPID,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
    }
    func stageHakchiGame(started: SNESStartupTrialResult, menu: SNESLibraryMenu, code: String, nonce: UUID,
                         direct: SNESHakchiTemporaryGameDelivery.DirectInputs? = nil) async throws -> SNESHakchiTemporaryGameDelivery.Staged {
        try trial.validateCurrent(); _ = try started.checkedExport(trial: trial)
        guard let client, let device = connectedDevice, device == started.after,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let expected = try SNESStartupTrialExpectation.checked(trial), id = UUID()
        let observation = try await client.readSNESStartupTrial(trial, challenge: id)
        guard observation.succeeded, observation.stderr.isEmpty else { throw SNESRuntimeBinding.failure() }
        let live = try SNESStartupTrialReport(observation.stdoutData, expected: expected, challenge: id)
        let previous = try SNESStartupTrialReport(started.reports[1], expected: expected, challenge: started.challenges[1])
        guard live.mcpPID == previous.mcpPID, live.daemonPID == previous.daemonPID,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let game = try await client.stageSNESTemporaryHakchiGame(trial: trial, started: started, menu: menu, code: code, nonce: nonce, challenge: UUID(), direct: direct)
        try trial.validateCurrent(); guard try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let finalID = UUID(), result = try await client.readSNESStartupTrial(trial, challenge: finalID)
        guard result.succeeded, result.stderr.isEmpty else { throw SNESRuntimeBinding.failure() }
        let final = try SNESStartupTrialReport(result.stdoutData, expected: expected, challenge: finalID)
        guard final.mcpPID == live.mcpPID, final.daemonPID == live.daemonPID,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        return game
    }
    func stageDirectPlayer(started: SNESStartupTrialResult, menu: SNESLibraryMenu, code: String, nonce: UUID,
        game: SNESHakchiTemporaryGameDelivery.Staged, modules: SNESHakchiModuleRelease.Modules, owner: Data, displayMode: String? = nil) async throws -> SNESHakchiTemporaryGameHandoff.DirectProof {
        try trial.validateCurrent(); _ = try started.checkedExport(trial: trial)
        guard let client, let device = connectedDevice, device == started.after,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let expected = try SNESStartupTrialExpectation.checked(trial), id = UUID()
        let observation = try await client.readSNESStartupTrial(trial, challenge: id)
        guard observation.succeeded, observation.stderr.isEmpty else { throw SNESRuntimeBinding.failure() }
        let live = try SNESStartupTrialReport(observation.stdoutData, expected: expected, challenge: id)
        let previous = try SNESStartupTrialReport(started.reports[1], expected: expected, challenge: started.challenges[1])
        guard live.mcpPID == previous.mcpPID, live.daemonPID == previous.daemonPID,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let proof = try await client.stageSNESTemporaryDirectPlayer(trial: trial, started: started, menu: menu, code: code,
            nonce: nonce, stageChallenge: game.challenge, stageReceipt: game.receipt, modules: modules, owner: owner, challenge: UUID(), displayMode: displayMode)
        try trial.validateCurrent(); guard try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let finalID = UUID(), result = try await client.readSNESStartupTrial(trial, challenge: finalID)
        guard result.succeeded, result.stderr.isEmpty else { throw SNESRuntimeBinding.failure() }
        let final = try SNESStartupTrialReport(result.stdoutData, expected: expected, challenge: finalID)
        guard final.mcpPID == live.mcpPID, final.daemonPID == live.daemonPID,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        return proof
    }
    func inspectHakchiGame(started: SNESStartupTrialResult, menu: SNESLibraryMenu, code: String, nonce: UUID,
                           stageChallenge: UUID, stageReceipt: Data, direct: SNESHakchiTemporaryGameHandoff.DirectProof? = nil) async throws -> Data {
        try trial.validateCurrent(); _ = try started.checkedExport(trial: trial)
        guard let client, let device = connectedDevice, device == started.after,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let expected = try SNESStartupTrialExpectation.checked(trial), id = UUID()
        let observation = try await client.readSNESStartupTrial(trial, challenge: id)
        guard observation.succeeded, observation.stderr.isEmpty else { throw SNESRuntimeBinding.failure() }
        let live = try SNESStartupTrialReport(observation.stdoutData, expected: expected, challenge: id)
        let previous = try SNESStartupTrialReport(started.reports[1], expected: expected, challenge: started.challenges[1])
        guard live.mcpPID == previous.mcpPID, live.daemonPID == previous.daemonPID,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let raw = try await client.inspectSNESTemporaryHakchiGame(trial: trial, started: started, menu: menu, code: code,
            nonce: nonce, stageChallenge: stageChallenge, stageReceipt: stageReceipt, challenge: UUID(), direct: direct)
        try trial.validateCurrent(); guard try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let finalID = UUID(), result = try await client.readSNESStartupTrial(trial, challenge: finalID)
        guard result.succeeded, result.stderr.isEmpty else { throw SNESRuntimeBinding.failure() }
        let final = try SNESStartupTrialReport(result.stdoutData, expected: expected, challenge: finalID)
        guard final.mcpPID == live.mcpPID, final.daemonPID == live.daemonPID,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        return raw
    }
    func observeDirectSRAM(started: SNESStartupTrialResult, menu: SNESLibraryMenu, code: String, nonce: UUID,
                           stageChallenge: UUID, stageReceipt: Data, direct: SNESHakchiTemporaryGameHandoff.DirectProof,
                           helper: Data) async throws -> SNESTemporarySRAMObservation.Value {
        try trial.validateCurrent(); _ = try started.checkedExport(trial: trial)
        guard let client, let device = connectedDevice, device == started.after,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let expected = try SNESStartupTrialExpectation.checked(trial)
        let original = try SNESStartupTrialReport(started.reports[1], expected: expected, challenge: started.challenges[1])
        // The temporary menu overlays the normal profile and init mounts. Its
        // dedicated observer checks those mounts and the original daemon.
        let request = try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: code, modules: direct.modules,
            owner: direct.owner, nonce: nonce, stageChallenge: stageChallenge, stageReceipt: stageReceipt,
            expected: expected, challenge: direct.challenge, directEntry: true, displayMode: direct.displayMode)
        let value = try await client.observeSNESTemporaryDirectSRAM(trial: trial, started: started, direct: request,
            directReceipt: direct.receipt, helper: helper, daemonPID: original.daemonPID, challenge: UUID())
        try trial.validateCurrent()
        guard try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        return value
    }
    func switchHakchiGame(started: SNESStartupTrialResult, menu: SNESLibraryMenu, code: String, nonce: UUID,
                          stageChallenge: UUID, stageReceipt: Data, direct: SNESHakchiTemporaryGameHandoff.DirectProof? = nil) async throws -> Data {
        try trial.validateCurrent(); _ = try started.checkedExport(trial: trial)
        guard let client, let device = connectedDevice, device == started.after,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let expected = try SNESStartupTrialExpectation.checked(trial), id = UUID()
        let observation = try await client.readSNESStartupTrial(trial, challenge: id)
        guard observation.succeeded, observation.stderr.isEmpty else { throw SNESRuntimeBinding.failure() }
        let live = try SNESStartupTrialReport(observation.stdoutData, expected: expected, challenge: id)
        let previous = try SNESStartupTrialReport(started.reports[1], expected: expected, challenge: started.challenges[1])
        guard live.mcpPID == previous.mcpPID, live.daemonPID == previous.daemonPID,
              try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        let raw = try await client.switchSNESTemporaryHakchiGame(trial: trial, started: started, menu: menu, code: code,
            nonce: nonce, stageChallenge: stageChallenge, stageReceipt: stageReceipt, mcpPID: live.mcpPID,
            daemonPID: live.daemonPID, challenge: UUID(), direct: direct)
        try trial.validateCurrent()
        guard try RecoveryProbeUSBRegistry.inventory() == [device] else { throw SNESRuntimeBinding.failure() }
        return raw
    }
    func disconnect() async {await client?.disconnect();client=nil;connectedDevice=nil}
}
