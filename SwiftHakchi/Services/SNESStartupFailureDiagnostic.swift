import Foundation

/// Bounded, read-only failure information from the disposable startup owner.
enum SNESStartupFailureDiagnostic {
    struct Value: Equatable { let phase: Int, error: Int }
    static func parse(_ data: Data) throws -> Value? {
        guard data.count <= 80, let text = String(data: data, encoding: .ascii), text.hasSuffix("\n") else { throw SNESRuntimeBinding.failure() }
        if text == "NONE\n" { return nil }
        let line = String(text.dropLast())
        guard !line.contains("\n"),
              line.range(of: #"^PHASE=(0|[1-9]|1[0-3]) ERRNO=([1-9][0-9]{0,3})$"#, options: .regularExpression) != nil else { throw SNESRuntimeBinding.failure() }
        let parts = line.split(separator: " ")
        guard parts.count == 2, let phase = Int(parts[0].dropFirst(6)), let error = Int(parts[1].dropFirst(6)),
              (0...13).contains(phase), (1...4095).contains(error) else { throw SNESRuntimeBinding.failure() }
        return .init(phase: phase, error: error)
    }
    static let command = #"""
    set -eu
    B=/mnt/swifthakchi/busybox
    f=/run/swifthakchi/trial-fd-failure
    test -f "$B" && test ! -L "$B"
    if test ! -e "$f" && test ! -L "$f"; then printf 'NONE\n'; exit 0; fi
    test -f "$f" && test ! -L "$f"
    info=$("$B" stat -c '%u %h %a %s' "$f"); set -- $info
    test "$#" = 4 && test "$1" = 0 && test "$2" = 1 && test "$3" = 600
    case "$4" in ''|*[!0-9]*) exit 1;; esac
    test "$4" -gt 0 && test "$4" -le 80
    "$B" cat "$f"
    """#
    static func capture(devices: [RecoveryProbeUSBDevice],
                        read: @Sendable (RecoveryProbeUSBDevice) async throws -> Data) async throws -> Data {
        guard devices.count == 1, let device = devices.first else { throw SNESRuntimeBinding.failure() }
        _ = try SNESStartupTrialUSBPolicy.nativeIdentity(device)
        let result = try await read(device)
        _ = try parse(result)
        return result
    }
}

/// Read-only breadcrumbs from the first disposable descriptor trial on this boot.
enum SNESStartupProgressDiagnostic {
    static func parse(_ data: Data) throws -> [Int] {
        guard data.count <= 120, let text = String(data: data, encoding: .ascii), text.hasSuffix("\n") else { throw SNESRuntimeBinding.failure() }
        if text == "NONE\n" { return [] }
        let lines = text.dropLast().split(separator: "\n", omittingEmptySubsequences: false)
        guard !lines.isEmpty, lines.count <= 12 else { throw SNESRuntimeBinding.failure() }
        for (offset, line) in lines.enumerated() where line != "PHASE=\(offset + 1)" {
            throw SNESRuntimeBinding.failure()
        }
        return Array(1...lines.count)
    }
    static let command = #"""
    set -eu
    B=/mnt/swifthakchi/busybox
    f=/run/swifthakchi/trial-fd-progress
    test -f "$B" && test ! -L "$B"
    if test ! -e "$f" && test ! -L "$f"; then printf 'NONE\n'; exit 0; fi
    test -f "$f" && test ! -L "$f"
    info=$("$B" stat -c '%u %h %a %s' "$f"); set -- $info
    test "$#" = 4 && test "$1" = 0 && test "$2" = 1 && test "$3" = 600
    case "$4" in ''|*[!0-9]*) exit 1;; esac
    test "$4" -gt 0 && test "$4" -le 120
    "$B" cat "$f"
    """#
    static func capture(devices: [RecoveryProbeUSBDevice],
                        read: @Sendable (RecoveryProbeUSBDevice) async throws -> Data) async throws -> Data {
        guard devices.count == 1, let device = devices.first else { throw SNESRuntimeBinding.failure() }
        _ = try SNESStartupTrialUSBPolicy.nativeIdentity(device)
        let result = try await read(device)
        _ = try parse(result)
        return result
    }
}

/// Reaped status from the temporary player, not proof that save data was flushed.
enum SNESStartupChildStatusDiagnostic {
    enum Value: Equatable { case exited(Int), signaled(Int) }
    static func parse(_ data: Data) throws -> Value? {
        guard data.count <= 32, let text = String(data: data, encoding: .ascii), text.hasSuffix("\n") else { throw SNESRuntimeBinding.failure() }
        if text == "NONE\n" { return nil }
        let line = String(text.dropLast())
        guard line.range(of: #"^(EXIT|SIGNAL)=(0|[1-9][0-9]{0,2})$"#, options: .regularExpression) != nil else { throw SNESRuntimeBinding.failure() }
        let parts = line.split(separator: "=")
        guard parts.count == 2, let number = Int(parts[1]) else { throw SNESRuntimeBinding.failure() }
        if parts[0] == "EXIT", (0...255).contains(number) { return .exited(number) }
        if parts[0] == "SIGNAL", (1...127).contains(number) { return .signaled(number) }
        throw SNESRuntimeBinding.failure()
    }
    static let command = #"""
    set -eu
    B=/mnt/swifthakchi/busybox
    f=/run/swifthakchi/trial-child-status
    test -f "$B" && test ! -L "$B"
    if test ! -e "$f" && test ! -L "$f"; then printf 'NONE\n'; exit 0; fi
    test -f "$f" && test ! -L "$f"
    info=$("$B" stat -c '%u %h %a %s' "$f"); set -- $info
    test "$#" = 4 && test "$1" = 0 && test "$2" = 1 && test "$3" = 600
    case "$4" in ''|*[!0-9]*) exit 1;; esac
    test "$4" -gt 0 && test "$4" -le 32
    "$B" cat "$f"
    """#
    static func capture(devices: [RecoveryProbeUSBDevice],
                        read: @Sendable (RecoveryProbeUSBDevice) async throws -> Data) async throws -> Data {
        guard devices.count == 1, let device = devices.first else { throw SNESRuntimeBinding.failure() }
        _ = try SNESStartupTrialUSBPolicy.nativeIdentity(device)
        let result = try await read(device)
        _ = try parse(result)
        return result
    }
}
