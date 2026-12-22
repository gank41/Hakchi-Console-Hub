import CryptoKit
import Foundation
import SwiftHakchiCore

/// Read-only interpretation of a direct player's interrupted-session record.
/// Matching and checksums detect mistakes and corruption; they do not
/// authenticate a console or authorize restoring, deleting, or launching.
struct SNESDirectPendingSession: Equatable, Sendable {
    let session: Data, nonce: Data
    let epoch: UInt64

    /// Repeat a read-only observation while the caller checks the attachment.
    /// Identical bytes still do not authenticate a console or prove writers
    /// have stopped; this routine does not select or modify any saved game.
    static func capture(workspace: String, matching request: SNESCompatibilityLaunchRequest,
                        validate: @Sendable () async throws -> Void,
                        read: @Sendable () async throws -> Data) async throws -> Self {
        try request.verifySource(); try await validate()
        let first = try await read()
        guard first.count == 163 else { throw failure() }
        try await validate()
        let second = try await read()
        try await validate()
        guard second.count == 163, first == second else { throw failure() }
        let record = try decode(second, workspace: workspace, matching: request)
        try request.verifySource(); try await validate()
        return record
    }

    static func decode(_ input: Data, workspace: String, matching request: SNESCompatibilityLaunchRequest) throws -> Self {
        let frame = Array(request.frame)
        guard frame.count == 107, frame[0..<8].elementsEqual("HCLREQ1\0".utf8),
              let game = String(bytes: frame[8..<19], encoding: .ascii),
              SNESRecoveryBinding.validGameCode(game),
              frame[19..<83].elementsEqual(request.source.sha256.utf8),
              request.source.directory.lastPathComponent == game,
              frame[83..<99].contains(where: { $0 != 0 }), frame[99..<107].contains(where: { $0 != 0 }) else {
            throw failure()
        }
        try request.verifySource()
        let record = try decode(input, workspace: workspace, game: game, romSHA256: request.source.sha256)
        try request.verifySource()
        return record
    }

    static func decode(_ input: Data, workspace: String, game: String, romSHA256: String) throws -> Self {
        guard SNESRecoveryBinding.validGameCode(game), romSHA256.utf8.count == 64,
              SNESRuntimeBinding.hex(romSHA256), input.count == 163 else { throw failure() }
        let bytes = Array(input)
        guard bytes[0..<8].elementsEqual("HCPEND1\0".utf8),
              bytes[8..<16].elementsEqual("HCLREQ1\0".utf8),
              bytes[16..<27].elementsEqual(game.utf8),
              bytes[27..<91].elementsEqual(romSHA256.utf8),
              bytes[91..<107].contains(where: { $0 != 0 }),
              bytes[115..<131].contains(where: { $0 != 0 }),
              bytes[131..<163].elementsEqual(SHA256.hash(data: Data(bytes[0..<131]))) else { throw failure() }
        let epoch = (0..<8).reduce(UInt64(0)) { $0 | (UInt64(bytes[107 + $1]) << (8 * $1)) }
        let expectedWorkspace = "pending-" + bytes[115..<131].map { String(format: "%02x", $0) }.joined()
        guard epoch > 0, workspace == expectedWorkspace else { throw failure() }
        return Self(session: Data(bytes[91..<107]), nonce: Data(bytes[115..<131]), epoch: epoch)
    }

    private static func failure() -> RecoveryProbeError {
        .refused("The interrupted game session could not be checked. Your saved games were not changed.")
    }
}

/// Untrusted metadata about pending direct-player sessions for one selected
/// game and ROM. This is a list of candidates, not a restore decision.
enum SNESDirectPendingInventory: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let workspace: String
        /// Nil means missing or unsafe; a short record is incomplete.
        let recordBytes: Int?
        let unsafeEntry: Bool
    }
    case observed([Entry])
    case unknown
    static let maximumBytes = 10 + 256 * 43

    func report(for game: String, playerVersion: UInt16? = nil, verifyRecord: (String) async throws -> Void) async throws -> String {
        switch self {
        case .unknown:
            return "The console has no compatibility save folder available to check for \(game). Games played with other players store their progress separately."
        case .observed(let entries) where entries.isEmpty:
            let message = "The compatibility player has no unfinished save record for \(game)."
            guard let playerVersion, SNESHakchiModuleRuntime.directDevices.contains(playerVersion) else { return message }
            return message + " This check can’t confirm whether the game saved your latest progress. Check inside the game. RESET returns to the game menu without showing a save slot."
        case .observed(let entries) where entries.count > 1:
            return "\(game) has \(entries.count) unfinished save records. Keep your backup so you can review the copies before restoring progress."
        case .observed(let entries):
            let entry = entries[0]
            guard !entry.unsafeEntry, entry.recordBytes == 163 else {
                return "An unfinished save record for \(game) is incomplete or unreadable. Keep your backup."
            }
            try await verifyRecord(entry.workspace)
            let message = "The unfinished save record for \(game) matches this game file. Keep your backup. This check did not change your progress."
            switch playerVersion {
            case 0x6a0e:
                return message + " This player can show C7 when you press RESET. If you used the setup guide, resume your saved player setup and choose Update the compatibility player. Keep any older setup files."
            case 0x6a0f:
                return message + " Open the game once. The player can finish a first save if a complete copy survived. If a later save finished copying, the player can check both copies and confirm the new save. If the game won’t open or progress is missing, stop and keep your backup."
            default:
                return message
            }
        }
    }

    static func validWorkspace(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        return bytes.count == 40 && bytes.prefix(8).elementsEqual("pending-".utf8) &&
            bytes[8...].allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
            bytes[8...].contains { $0 != 48 }
    }

    static func decode(_ raw: Data) throws -> Self {
        func failure() -> RecoveryProbeError { .refused("Interrupted game sessions could not be checked. Your saved games were not changed.") }
        guard raw.count >= 10, raw.count <= maximumBytes else { throw failure() }
        let bytes = Array(raw)
        guard bytes[0..<8].elementsEqual("HCDPIN1\0".utf8) else { throw failure() }
        let count = Int(bytes[8]) | Int(bytes[9]) << 8
        if count == 65_535 {
            guard bytes.count == 10 else { throw failure() }
            return .unknown
        }
        guard count <= 256, bytes.count == 10 + count * 43 else { throw failure() }
        var entries: [Entry] = []; entries.reserveCapacity(count)
        for index in 0..<count {
            let offset = 10 + index * 43
            guard let workspace = String(bytes: bytes[offset..<offset+40], encoding: .ascii), validWorkspace(workspace),
                  entries.last.map({ $0.workspace < workspace }) ?? true else { throw failure() }
            let present = bytes[offset+40], size = Int(bytes[offset+41]) | Int(bytes[offset+42]) << 8
            guard present <= 2, size <= 163, present == 1 || size == 0 else { throw failure() }
            entries.append(.init(workspace: workspace, recordBytes: present == 1 ? size : nil, unsafeEntry: present == 2))
        }
        return .observed(entries)
    }

    static func capture(matching request: SNESCompatibilityLaunchRequest,
                        validate: @Sendable () async throws -> Void,
                        read: @Sendable () async throws -> Data) async throws -> Self {
        try request.verifySource(); try await validate()
        let first = try await read()
        guard first.count <= maximumBytes else { throw SNESLibraryMenu.failure() }
        try await validate(); let second = try await read(); try await validate()
        guard second.count <= maximumBytes, first == second else { throw SNESLibraryMenu.failure() }
        let inventory = try decode(second)
        try request.verifySource(); try await validate()
        return inventory
    }
}

/// A single bounded request to the read-only direct recovery helper. The
/// caller must independently trust BusyBox and exclude in-place writes to the
/// helper while it is checked and executed. A held descriptor prevents path
/// replacement from changing which helper is run. This does not install the
/// helper or authorize recovery.
struct SNESDirectPendingCommand: Sendable {
    let command: String, input: Data

    static func prepare(request: SNESCompatibilityLaunchRequest, workspace: String, helperSHA256: String) throws -> Self {
        guard SNESDirectPendingInventory.validWorkspace(workspace) else { throw SNESLibraryMenu.failure() }
        return try prepare(request: request, suffix: Data(workspace.utf8), helperSHA256: helperSHA256, mode: "--observe-pending")
    }

    static func prepareList(request: SNESCompatibilityLaunchRequest, helperSHA256: String) throws -> Self {
        try prepare(request: request, suffix: Data(), helperSHA256: helperSHA256, mode: "--list-pending")
    }

    private static func prepare(request: SNESCompatibilityLaunchRequest, suffix: Data, helperSHA256: String, mode: String) throws -> Self {
        guard helperSHA256 == SNESDirectRecoveryHelper.sha256,
              (mode == "--observe-pending" && suffix.count == 40) || (mode == "--list-pending" && suffix.isEmpty) else {
            throw SNESLibraryMenu.failure()
        }
        _ = try SNESDirectRecoveryHelper.bundled()
        let checked = try SNESCompatibilityPreflightCommand.prepare(request: request, helperSHA256: helperSHA256)
        let input = checked.input + suffix
        guard input.count == 107 + suffix.count else { throw SNESLibraryMenu.failure() }
        let command = "B=/mnt/swifthakchi/busybox; P=/mnt/swifthakchi/\(SNESDirectRecoveryHelper.consoleFilename); [ -f \"$P\" ] && [ ! -L \"$P\" ] || exit 1; exec 9<\"$P\" || exit 1; [ -f /proc/self/fd/9 ] || exit 1; h=$(\"$B\" sha256sum \"/proc/self/fd/9\") || exit 1; [ \"${h%% *}\" = '" + helperSHA256 + "' ] || exit 1; \"$B\" head -c " + String(input.count) + " | /proc/self/fd/9 " + mode
        guard command.utf8.count < 1020 else { throw SNESLibraryMenu.failure() }
        return .init(command: command, input: input)
    }
}

/// Bundled ARM inspector. Loading this resource never installs it or enables
/// a console write. The digest pins the reproducible, stripped build.
enum SNESDirectRecoveryHelper {
    static let sha256 = "767b0921934f245b3dcfa11ec79ee7811699a3f8974daf8acaff0cf17615b3f9"
    static let byteCount = 61_476

    static var consoleFilename: String { "direct-recovery-" + sha256 }

    static func validate(_ bytes: Data) throws {
        guard bytes.count == byteCount, BackupManifest.digest(bytes) == sha256 else { throw SNESLibraryMenu.failure() }
        let executable = try ARMRuntimeELF(data: bytes)
        guard executable.type == 2, executable.interpreter == nil, executable.dependencies.isEmpty else { throw SNESLibraryMenu.failure() }
    }

    static func bundled() throws -> Data {
        guard let url = Bundle.appBundle.url(forResource: "direct-recovery", withExtension: nil,
                                             subdirectory: "SNESCompatibilityDirectOwner") else { throw SNESLibraryMenu.failure() }
        let bytes = try RecoveryMaterialReader.readFile(at: url, maximumBytes: byteCount, exactBytes: byteCount)
        try validate(bytes)
        return bytes
    }
}
