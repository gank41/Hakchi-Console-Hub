import Foundation
import CryptoKit

/// An FEL USB ID alone cannot identify a Sega console. Use only the pinned RAM session.
enum GenesisBackup {
    struct Source: Equatable, Sendable {
        let device: String
        let bytes: Int
    }
    struct Receipt: Codable, Equatable, Sendable {
        let format: String
        let bytes: Int
        let sha256: String
    }
    static let identityError = RecoveryProbeError.refused("Could not confirm a first-generation Sega Mini. Check the model and USB cable. No backup was accepted.")
    static let layoutError = RecoveryProbeError.refused("The Sega storage layout was not recognized or the data was in use. No backup was accepted.")
    static let mismatch = RecoveryProbeError.refused("The data did not match the backup. Keep your earlier copies and try again.")
    static let probe = #"""
    set -eu
    printf 'HUB_SEGA_1\n'
    uname -r
    cat /proc/cmdline
    sha256sum /hakchi/init | cut -d' ' -f1
    sha256sum /hakchi/rootfs/etc/preinit.d/b0000_defines | cut -d' ' -f1
    test -f /newroot/usr/game/m2engage
    test -s /newroot/usr/game/version
    test ! -e /newroot/etc/clover
    sntool ismd >/dev/null 2>&1 || sunxi-part | grep -qF boot-res
    printf 'MEGA_DRIVE\n'
    sntool devmem 0x01c23800 32 | hexdump -v -e '4/4 "%08x"' -n16
    printf '\nMOUNTS\n'
    cat /proc/mounts
    printf 'END\n'
    """#
    static let partitionQuery = #"""
    set -eu
    sunxi-part
    printf '\nSECTORS\n'
    for f in /sys/class/block/nand?; do
      dev=$(basename "$f")
      test -b "/dev/$dev" || continue
      printf '%s=' "$dev"; cat "$f/size"
    done
    """#

    static func observation(_ text: String) throws -> RecoveryProbeObservation {
        let lines = text.components(separatedBy: "\n")
        guard text.utf8.count <= 65536, text.utf8.allSatisfy({ $0 == 10 || (32...126).contains($0) }),
              lines.count >= 12, lines[0] == "HUB_SEGA_1", lines[1] == "3.4.113.29-madmonkey",
              lines[2].split(separator: " ").filter({ $0.contains("hakchi-") }).sorted() == ["hakchi-memboot", "hakchi-shell"],
              lines[3] == "ede443827300aff46995b97bb73c221aba2a1e9a38c710160a2fa28fdaec45b0",
              lines[4] == "14a1dd7e3dae28339312fc379087c3e37119ce5684286e09a521f8cda318ae62",
              lines[5] == "MEGA_DRIVE", lines[6].count == 32, lines[6].allSatisfy(\.isHexDigit),
              lines[6].contains(where: { $0 != "0" }), lines[7] == "MOUNTS", lines.suffix(2) == ["END", ""] else { throw identityError }
        let mounts = Array(lines.dropFirst(8).dropLast(2))
        var roots = 0
        for line in mounts {
            let fields = line.split(separator: " ")
            guard fields.count == 6 else { throw identityError }
            let path = fields[1], options = fields[3].split(separator: ",")
            if path == "/newroot" {
                guard fields[2] == "squashfs" else { throw identityError }
                roots += 1
            }
            if path.hasPrefix("/var/lib") || path.hasPrefix("/newroot/var/lib") ||
                path.hasPrefix("/newroot/usr") || path.hasPrefix("/newroot/etc") { throw identityError }
            if fields[0].hasPrefix("/dev/") || ["squashfs","ext2","ext3","ext4","vfat","f2fs"].contains(String(fields[2])) {
                guard options.contains("ro"), !options.contains("rw") else { throw identityError }
            }
        }
        guard roots == 1 else { throw identityError }
        let result = RecoveryProbeObservation(kernel: lines[1], board: "md", hwid: lines[6], mounts: mounts)
        try RecoveryProbePolicy.requireRAMScratch(result)
        return result
    }

    static func source(_ text: String, mounts: [String]) throws -> Source {
        let parts = text.components(separatedBy: "\nSECTORS\n")
        guard parts.count == 2, text.utf8.count <= 65536 else { throw layoutError }
        var found: Source?
        var devices = Set<String>()
        for row in parts[0].split(whereSeparator: \.isWhitespace) {
            let fields = row.split(separator: ":", omittingEmptySubsequences: false)
            if fields.first == "mbr" { continue }
            guard fields.count == 3, fields[0].count == 5, fields[0].hasPrefix("nand"),
                  let last = fields[0].utf8.last, (97...122).contains(last),
                  devices.insert(String(fields[0])).inserted, !fields[1].isEmpty,
                  let sectors = Int(fields[2]), String(sectors) == fields[2] else { throw layoutError }
            guard fields[1] == "data" || fields[1] == "rootfs_data" else { continue }
            let device = String(fields[0])
            let sizes = parts[1].split(separator: "\n").filter { $0.hasPrefix(device + "=") }
            guard found == nil, (2048...4_194_304).contains(sectors), sizes == [Substring("\(device)=\(sectors)")],
                  !mounts.contains(where: { $0.hasPrefix("/dev/" + device + " ") }) else { throw layoutError }
            found = Source(device: device, bytes: sectors * 512)
        }
        guard let found, parts[0].contains(":boot-res:"), parts[0].contains(":rootfs:") else { throw layoutError }
        return found
    }

    static func verify(_ folder: URL) throws -> Receipt {
        try GenesisFiles.requireFolder(folder)
        let receipt = try JSONDecoder().decode(Receipt.self, from: GenesisFiles.read(folder.appendingPathComponent("backup.json"), limit: 4096))
        let url = folder.appendingPathComponent("data.img")
        let attrs = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard receipt.format == "sega-mini-data-1", (1_048_576...2_147_483_648).contains(receipt.bytes),
              receipt.bytes % 512 == 0, attrs.isSymbolicLink == false, attrs.isRegularFile == true,
              attrs.fileSize == receipt.bytes else { throw mismatch }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256(), count = 0
        while let data = try file.read(upToCount: 4 * 1024 * 1024), !data.isEmpty {
            count += data.count
            guard count <= receipt.bytes else { throw mismatch }
            hash.update(data: data)
        }
        guard count == receipt.bytes, hex(hash.finalize()) == receipt.sha256 else { throw mismatch }
        return receipt
    }

    private static func hex(_ value: SHA256.Digest) -> String {
        value.map { String(format: "%02x", $0) }.joined()
    }

    static func save(root: URL, bytes: Int, digest: @Sendable () async throws -> String,
                     read: @Sendable (Int, Int) async throws -> Data,
                     progress: @Sendable (String) async -> Void) async throws -> URL {
        try GenesisFiles.requireFolder(root)
        let fm = FileManager.default
        guard (1_048_576...2_147_483_648).contains(bytes), bytes % 512 == 0 else { throw layoutError }
        let free = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let free, free < bytes + 16_777_216 { throw RecoveryProbeError.refused("Free some space on the backup drive and try again.") }
        let id = UUID().uuidString
        let pending = root.appendingPathComponent(".sega-\(id).partial")
        let folder = root.appendingPathComponent("Genesis Mini Data " + id)
        try fm.createDirectory(at: pending, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published { try? fm.removeItem(at: pending) } }
        await progress("1 of 3 · Checking your Sega data")
        let expected = try await digest()
        guard expected.count == 64, expected.allSatisfy(\.isHexDigit) else { throw mismatch }
        let url = pending.appendingPathComponent("data.img")
        try Data().write(to: url, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var amount = 0, hash = SHA256()
        while amount < bytes {
            try Task.checkCancellation()
            let length = min(4 * 1024 * 1024, bytes - amount)
            await progress("2 of 3 · Copying to your Mac (\(amount * 100 / bytes)%)")
            let chunk = try await read(amount / 512, length / 512)
            guard chunk.count == length else { throw mismatch }
            try handle.write(contentsOf: chunk)
            hash.update(data: chunk)
            amount += length
        }
        try handle.synchronize()
        try handle.close()
        await progress("3 of 3 · Comparing both copies")
        guard hex(hash.finalize()) == expected, try await digest() == expected else { throw mismatch }
        let receipt = Receipt(format: "sega-mini-data-1", bytes: bytes, sha256: expected)
        try JSONEncoder().encode(receipt).write(to: pending.appendingPathComponent("backup.json"), options: .withoutOverwriting)
        guard try verify(pending) == receipt else { throw mismatch }
        try Task.checkCancellation()
        try fm.moveItem(at: pending, to: folder)
        published = true
        return folder
    }

    static func capture(inputs: RecoveryBootInputs, root: URL,
                        progress: @escaping @Sendable (String) async -> Void) async throws -> URL {
        let shell = SSHService()
        let io = NativeRecoveryProbeIO(shell: shell, observationCommand: probe)
        let (_, url) = try await RecoverySessionCoordinator().run(inputs: inputs, io: io,
            progress: { stage in await progress(stage.title) }, validateObservation: { try observation($0) }) { context in
            @Sendable func run(_ command: String, _ size: Int) async throws -> Data {
                try Task.checkCancellation()
                guard try await io.inventory() == [context.after] else { throw identityError }
                let reply = try await shell.executeBounded(command, stdoutLimit: size + 1, stderrLimit: 16384, timeout: 300000)
                guard reply.transportCode == 0, reply.exitCode == 0, reply.stderr.isEmpty, reply.stdout.count <= size,
                      try await io.inventory() == [context.after] else { throw layoutError }
                return reply.stdout
            }
            @Sendable func check() async throws -> Source {
                let current = try observation(await io.observe())
                guard current.hwid == context.observation.hwid, current.mounts == context.observation.mounts else { throw identityError }
                let layout = try await run(partitionQuery, 65536)
                guard let text = String(data: layout, encoding: .ascii) else { throw layoutError }
                return try source(text, mounts: current.mounts)
            }
            await progress("Finding the Sega data to back up")
            let data = try await check()
            return try await save(root: root, bytes: data.bytes, digest: {
                guard try await check() == data else { throw layoutError }
                let hash = try await run("sha256sum /dev/" + data.device, 256)
                guard try await check() == data, let text = String(data: hash, encoding: .ascii),
                      text == String(text.prefix(64)) + "  /dev/" + data.device + "\n" else { throw mismatch }
                return String(text.prefix(64))
            }, read: { start, count in
                try await run("dd if=/dev/\(data.device) bs=512 skip=\(start) count=\(count) 2>/dev/null", count * 512)
            }, progress: progress)
        }
        return url
    }
}
