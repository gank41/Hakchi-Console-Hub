import Foundation

/// Passive diagnostics for the startup trial's USB identity, not the older
/// one-game RAM trial identity. No process is signalled and no file is written.
enum SNESStartupProcessDiagnostic {
    static func capture(devices: [RecoveryProbeUSBDevice],
                        read: @Sendable (RecoveryProbeUSBDevice) async throws -> Data) async throws -> Data {
        let result = try await captureRaw(devices: devices, read: read)
        _ = try SNESNativeProcessSnapshot.parse(result, allowTemporaryTrial: true, allowHakchiTrial: true)
        return result
    }
    /// Retains bounded, printable output from the fixed reader for a private
    /// diagnostic when the structured parser rejects an unexpected frame.
    static func captureRaw(devices: [RecoveryProbeUSBDevice],
                           read: @Sendable (RecoveryProbeUSBDevice) async throws -> Data) async throws -> Data {
        guard devices.count == 1, let device = devices.first else { throw SNESRuntimeBinding.failure() }
        _ = try SNESStartupTrialUSBPolicy.nativeIdentity(device)
        let result = try await read(device)
        guard !result.isEmpty, result.count <= 65536,
              result.allSatisfy({ $0 == 10 || (32...126).contains($0) }) else { throw SNESRuntimeBinding.failure() }
        return result
    }
}
