import CryptoKit
import Foundation

/// Read-only interpretation of the direct player's candidate save format.
/// A checksum detects corruption; it does not authenticate a console, prove
/// which save is newest, or authorize restoration or checkpoint removal.
struct SNESDirectSavePair: Equatable, Sendable {
    let sram: Data, clock: Data, session: Data
    let epoch: UInt64

    /// Bind an observation to the game's current reviewed ROM. The stored
    /// session is historical and need not match the new request's session.
    static func decode(_ input: Data, matching request: SNESCompatibilityLaunchRequest) throws -> Self {
        let frame = Array(request.frame)
        guard frame.count == 107, frame[0..<8].elementsEqual("HCLREQ1\0".utf8),
              let game = String(bytes: frame[8..<19], encoding: .ascii),
              frame[19..<83].elementsEqual(request.source.sha256.utf8),
              request.source.directory.lastPathComponent == game,
              frame[83..<99].contains(where: { $0 != 0 }), frame[99..<107].contains(where: { $0 != 0 }) else {
            throw RecoveryProbeError.refused("The selected game could not be checked. The original save was not changed.")
        }
        try request.verifySource()
        let result = try decode(input, game: game, romSHA256: request.source.sha256)
        try request.verifySource()
        return result
    }

    static func decode(_ input: Data, game: String, romSHA256: String) throws -> Self {
        let headerSize = 219, limit = 131_072
        let core = "1f591a28ed57bc9ccee389a8468991878be481fdd1abffe3b40f52cae2deb0e7"
        func failure() -> RecoveryProbeError {
            .refused("This compatibility save could not be read for the selected game. The original save was not changed.")
        }
        guard SNESRecoveryBinding.validGameCode(game), romSHA256.utf8.count == 64,
              SNESRuntimeBinding.hex(romSHA256), input.count >= headerSize,
              input.count <= headerSize + 2 * limit else { throw failure() }
        let b = Array(input)
        guard b[0..<8].elementsEqual("HCSPV1\0\0".utf8), b[8..<16].elementsEqual("HCLREQ1\0".utf8),
              b[16..<27].elementsEqual(game.utf8), b[27..<91].elementsEqual(romSHA256.utf8),
              b[115..<179].elementsEqual(core.utf8), b[91..<107].contains(where: { $0 != 0 }) else { throw failure() }
        let epoch = (0..<8).reduce(UInt64(0)) { $0 | (UInt64(b[107 + $1]) << (8 * $1)) }
        func little32(_ offset: Int) -> Int {
            Int((0..<4).reduce(UInt32(0)) { $0 | (UInt32(b[offset + $1]) << (8 * $1)) })
        }
        let sramLength = little32(179), clockLength = little32(183)
        guard epoch > 0, sramLength <= limit, clockLength <= limit, sramLength + clockLength > 0,
              b.count == headerSize + sramLength + clockLength else { throw failure() }
        var hash = SHA256()
        hash.update(data: Data(b[0..<187])); hash.update(data: Data(b[headerSize...]))
        guard b[187..<219].elementsEqual(hash.finalize()) else { throw failure() }
        let clockOffset = headerSize + sramLength
        return Self(sram: Data(b[headerSize..<clockOffset]), clock: Data(b[clockOffset..<b.count]),
                    session: Data(b[91..<107]), epoch: epoch)
    }
}
