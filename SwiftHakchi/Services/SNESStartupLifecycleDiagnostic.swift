import Foundation

/// A fixed read-only observation of the disposable startup trial. It cannot
/// operate on a normally installed menu or authorize a write or a sync.
enum SNESStartupLifecycleDiagnostic {
    static let command = #"""
    set -eu
    B=/mnt/swifthakchi/busybox
    f=/run/swifthakchi/trial-owner-lifecycle
    test -f "$B" && test ! -L "$B"
    test -f "$f" && test ! -L "$f"
    size=$("$B" wc -c < "$f")
    test "$size" -gt 0 && test "$size" -le 4096
    "$B" cat "$f"
    """#

    static func capture(devices: [RecoveryProbeUSBDevice],
                        read: @Sendable (RecoveryProbeUSBDevice) async throws -> Data) async throws -> Data {
        guard devices.count == 1, let device = devices.first else { throw SNESRuntimeBinding.failure() }
        _ = try SNESStartupTrialUSBPolicy.nativeIdentity(device)
        let result = try await read(device)
        _ = try SNESRAMLifecycleObservation.parse(result)
        return result
    }
}
