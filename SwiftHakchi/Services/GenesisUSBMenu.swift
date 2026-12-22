import Foundation
import Darwin
import SwiftHakchiCore

enum GenesisRegion: String, CaseIterable, Sendable {
    case usa = "md-usa", europe = "md-eur", japan = "md-jpn", asia = "md-asia"
    var name: String {
        switch self {
        case .usa: "United States"
        case .europe: "Europe"
        case .japan: "Japan"
        case .asia: "Asia"
        }
    }
}

enum GenesisFiles {
    static func requireFolder(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false else {
            throw RecoveryProbeError.refused("Choose a real folder. A link cannot be used here.")
        }
    }

    static func read(_ url: URL, limit: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size > 0, size <= limit else {
            throw RecoveryProbeError.refused("Check the file “\(url.lastPathComponent)”. It must be an ordinary, complete file.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: size + 1), data.count == size else {
            throw RecoveryProbeError.refused("A file changed while it was being checked. Try again.")
        }
        return data
    }
}

/// Only the region folder is published. No Nintendo sync, drive formatting or console writes.
enum GenesisUSBMenu {
    struct Receipt: Codable, Equatable, Sendable {
        let format: String
        let files: [String: String]
    }
    struct Result: Sendable {
        let folder: URL
        let previous: URL?
        let unchanged: Bool
    }
    static let marker = ".console-hub-genesis.json"
    static let conflict = RecoveryProbeError.refused("This folder already has games or changes that Console Hub cannot safely replace. Choose an empty drive or folder.")
    static func selected(_ games: [Game]) -> [Game] {
        games.filter { $0.consoleType == .megaDrive && $0.source == .local && $0.isSelected }
    }

    static func package(_ game: Game, index: Int) throws -> (String, [String: Data]) {
        guard game.code.range(of: #"^CLV-[PG]-[A-Z0-9]{5}$"#, options: .regularExpression) != nil, game.code.utf8.count == 11,
              !game.romPath.isEmpty, game.romPath.hasPrefix("/") else { throw SyncPlanError.invalidInput("Reimport this game before copying it.") }
        let source = URL(fileURLWithPath: game.romPath, isDirectory: true)
        try GenesisFiles.requireFolder(source)
        let args = try LaunchCommand.arguments(in: game.commandLine)
        let builtin = ["/bin/m2engage"]
        let optional = ["/bin/retroarch-clover", "-L", "/bin/genesis_plus_gx_libretro.so"]
        let launcher = Array(args.dropLast())
        guard launcher == builtin || launcher == optional, let rom = args.last else {
            throw SyncPlanError.invalidInput("Check the player for “\(game.name)”. The USB menu supports the built-in Sega player or Genesis Plus GX.")
        }
        let leaf = (rom as NSString).lastPathComponent
        guard source.lastPathComponent == game.code, rom == "/var/games/\(game.code)/\(leaf)",
              ["gen","md","bin"].contains((leaf as NSString).pathExtension.lowercased()) else {
            throw SyncPlanError.invalidInput("Check the game file for “\(game.name)” in your Mac library.")
        }
        let data = try GenesisFiles.read(source.appendingPathComponent(leaf), limit: 32 * 1024 * 1024)
        guard data.count >= 512, data[256..<260].elementsEqual("SEGA".utf8) else {
            throw SyncPlanError.invalidInput("“\(game.name)” does not appear to be a Genesis cartridge file. Check it or deselect it and try again.")
        }
        let code = "CLV-G-" + game.code.suffix(5)
        let desktop = DesktopFile()
        desktop.code = code
        desktop.exec = launcher.joined(separator: " ") + " /var/games/\(code)/\(code).md"
        desktop.profilePath = "/var/saves"
        desktop.iconPath = "/var/games"
        func line(_ value: String) -> String {
            value.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
        }
        desktop.name = line(game.name)
        desktop.sortName = game.sortName.isEmpty ? desktop.name : line(game.sortName)
        desktop.publisher = line(game.publisher)
        desktop.copyright = line(game.copyright)
        desktop.genre = line(game.genre)
        desktop.releaseDate = line(game.releaseDate)
        desktop.players = min(8, max(game.players, 1))
        desktop.simultaneous = game.simultaneous
        desktop.saveCount = min(4, max(0, game.saveCount))
        desktop.description = line(game.description)
        desktop.index = String(index)
        desktop.demoTime = "0"
        let art = source.appendingPathComponent(game.code + ".png")
        let cover = FileManager.default.fileExists(atPath: art.path)
            ? try GenesisFiles.read(art, limit: 16 * 1024 * 1024) : GameSyncService.generatePlaceholderPNG()
        return (code, [
            code + ".desktop": desktop.toData(), code + ".md": data,
            code + ".png": resizeCoverArt(data: cover, width: game.consoleType.coverWidth, height: game.consoleType.coverHeight),
            code + "_small.png": resizeCoverArt(data: cover, width: 40, height: 40)
        ])
    }

    // Enumerate the actual tree. Never interpret paths in a removable drive's receipt as instructions.
    static func verified(_ directory: URL, region: GenesisRegion) throws -> Receipt {
        let fm = FileManager.default
        // Finder may add a view-settings file after Show in Finder. Preserve it with
        // the previous menu, but still reject links and any other extra entries.
        func entries(_ folder: URL) throws -> Set<String> {
            var names = Set(try fm.contentsOfDirectory(atPath: folder.path))
            if names.remove(".DS_Store") != nil {
                let file = folder.appendingPathComponent(".DS_Store")
                let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
                guard values.isRegularFile == true, values.isSymbolicLink == false else { throw conflict }
            }
            return names
        }
        try GenesisFiles.requireFolder(directory)
        guard try entries(directory) == [marker, "000"] else { throw conflict }
        let receipt = try JSONDecoder().decode(Receipt.self, from: GenesisFiles.read(directory.appendingPathComponent(marker), limit: 2_000_000))
        let page = directory.appendingPathComponent("000")
        try GenesisFiles.requireFolder(page)
        var hashes = [String: String]()
        for code in try entries(page) {
            guard code.range(of: #"^CLV-G-[A-Z0-9]{5}$"#, options: .regularExpression) != nil else { throw conflict }
            let game = page.appendingPathComponent(code)
            try GenesisFiles.requireFolder(game)
            let names = Set([".md",".desktop",".png","_small.png"].map { code + $0 })
            guard try entries(game) == names else { throw conflict }
            for name in names {
                let data = try GenesisFiles.read(game.appendingPathComponent(name), limit: 32 * 1024 * 1024)
                hashes[code + "/" + name] = BackupManifest.digest(data)
            }
        }
        guard !hashes.isEmpty, receipt == Receipt(format: "genesis-1/" + region.rawValue, files: hashes) else { throw conflict }
        return receipt
    }

    static func sync(games: [Game], root: URL, region: GenesisRegion,
                     progress: @Sendable (Int, Int) async -> Void = { _,_ in }) async throws -> Result {
        let list = selected(games).sorted { $0.code < $1.code }
        guard !list.isEmpty else { throw SyncPlanError.invalidInput("Select at least one added Genesis game.") }
        let fm = FileManager.default
        try GenesisFiles.requireFolder(root)
        var parent = root
        for component in ["hakchi", "games"] {
            parent.appendPathComponent(component, isDirectory: true)
            if !fm.fileExists(atPath: parent.path) { try fm.createDirectory(at: parent, withIntermediateDirectories: false) }
            try GenesisFiles.requireFolder(parent)
        }
        let target = parent.appendingPathComponent(region.rawValue, isDirectory: true)
        let old: Receipt?
        if fm.fileExists(atPath: target.path) {
            guard let checked = try? verified(target, region: region) else { throw conflict }
            old = checked
        } else { old = nil }
        let staging = parent.appendingPathComponent(".hub-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        var published = false
        defer { if !published { try? fm.removeItem(at: staging) } }
        let page = staging.appendingPathComponent("000")
        try fm.createDirectory(at: page, withIntermediateDirectories: false)
        var hashes = [String: String]()
        for (index, game) in list.enumerated() {
            try Task.checkCancellation()
            await progress(index + 1, list.count)
            let (code, files) = try package(game, index: index)
            let directory = page.appendingPathComponent(code)
            try fm.createDirectory(at: directory, withIntermediateDirectories: false)
            for (name, data) in files {
                try data.write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
                hashes[code + "/" + name] = BackupManifest.digest(data)
            }
        }
        let receipt = Receipt(format: "genesis-1/" + region.rawValue, files: hashes)
        try JSONEncoder().encode(receipt).write(to: staging.appendingPathComponent(marker), options: .withoutOverwriting)
        await progress(0, list.count)
        guard try verified(staging, region: region) == receipt else { throw conflict }
        try Task.checkCancellation()
        if let old {
            guard try verified(target, region: region) == old else { throw conflict }
            if old == receipt { return Result(folder: target, previous: nil, unchanged: true) }
        }
        let previous = root.appendingPathComponent("Previous \(region.rawValue) menu " + UUID().uuidString)
        if old != nil { try fm.moveItem(at: target, to: previous) }
        do {
            try fm.moveItem(at: staging, to: target)
            published = true
            guard try verified(target, region: region) == receipt else { throw conflict }
        } catch {
            if published { try? fm.moveItem(at: target, to: staging) }
            if old != nil {
                do { try fm.moveItem(at: previous, to: target) }
                catch { throw RecoveryProbeError.refused("The copy stopped. Your earlier menu is in “\(previous.lastPathComponent)”. Keep it and reconnect the drive before trying again.") }
            }
            throw error
        }
        return Result(folder: target, previous: old == nil ? nil : previous, unchanged: false)
    }
}
