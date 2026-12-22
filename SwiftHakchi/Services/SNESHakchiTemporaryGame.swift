import Foundation

/// Inert single-game menu material. Its paths are temporary and it does not
/// upload files, create a profile, restart the menu, or authorize a console.
struct SNESHakchiTemporaryGame: Sendable {
    let root: String, code: String, desktop: Data, launcher: Data, rom: Data, artwork: Data, thumbnail: Data
    static func prepareDirect(menu: SNESLibraryMenu, code: String, nonce: UUID,
                              modules: SNESHakchiModuleRelease.Modules, owner: Data, displayMode: String? = nil, deviceVersion: UInt16 = 0x6a0c) throws -> Self {
        let game = try prepare(menu: menu, code: code, nonce: nonce)
        let plan = try SNESHakchiTemporaryDirectLaunch.prepare(menu: menu, code: code, modules: modules, owner: owner, nonce: nonce, displayMode: displayMode, deviceVersion: deviceVersion)
        guard plan.gameRoot == game.root, plan.gameCode == game.code,
              plan.files["compat/alien3.smc"]?.bytes == game.rom else { throw SNESLibraryMenu.failure() }
        let launch = try SNESHakchiTemporaryDirectLauncher.entry(plan: plan, nonce: nonce)
        return .init(root: game.root, code: game.code, desktop: game.desktop, launcher: launch,
                     rom: game.rom, artwork: game.artwork, thumbnail: game.thumbnail)
    }
    static func prepare(menu: SNESLibraryMenu, code: String, nonce: UUID) throws -> Self {
        try menu.validate()
        guard menu.description.version == 6,
              let item = menu.description.placements.first(where: { $0.code == code && $0.kind == "compat" }),
              let romName = item.rom, let rom = menu.objects[romName],
              let suffix = romName.split(separator: ".").last, ["sfc", "smc"].contains(String(suffix)) else { throw SNESLibraryMenu.failure() }
        for source in menu.sources { try source.verify() }
        let original = String(format: "pages/%03d/%@/%@", item.page, code, code)
        guard let desktop = menu.files[original + ".desktop"], let artwork = menu.files[original + ".png"],
              let thumbnail = menu.files[original + "_small.png"], let text = String(data: desktop, encoding: .utf8) else { throw SNESLibraryMenu.failure() }
        let root = "/tmp/swifthakchi-hakchi-game-" + nonce.uuidString
        let trialCode = "CLV-U-" + String(nonce.uuidString.replacingOccurrences(of: "-", with: "").prefix(5))
        guard !menu.description.placements.contains(where: { $0.code == trialCode }) else { throw SNESLibraryMenu.failure() }
        let replacements: [String: String] = [
            "Exec": root + "/launch",
            "Path": root + "/profile",
            "Icon": root + "/menu/" + trialCode + "/" + trialCode + ".png",
            "Code": trialCode
        ]
        var seen = Set<String>()
        let lines = try text.components(separatedBy: "\n").map { line -> String in
            guard let split = line.firstIndex(of: "=") else { return line }
            let key = String(line[..<split])
            guard let replacement = replacements[key] else { return line }
            guard seen.insert(key).inserted else { throw SNESLibraryMenu.failure() }
            return key + "=" + replacement
        }
        guard seen == Set(replacements.keys) else { throw SNESLibraryMenu.failure() }
        let edited = Data(lines.joined(separator: "\n").utf8)
        let fields = try SNESOneGameMenu.fields(edited)
        guard fields["exec"] == replacements["Exec"], fields["path"] == replacements["Path"],
              fields["icon"] == replacements["Icon"], fields["code"] == trialCode else { throw SNESLibraryMenu.failure() }
        // The upstream child uses the final value of each option. Override
        // manager-provided save paths last so the trial player uses RAM paths.
        // This does not establish what the manager itself writes before launch.
        let launcher = """
        #!/bin/sh
        exec /mnt/swifthakchi/hakchi-module/bin/snes9x2010 \(root)/game.\(suffix) "$@" \\
          --rollback-input-dir \(root)/profile/input --rollback-output-dir \(root)/profile/output \\
          --load-state-file \(root)/profile/input/savestate --save-on-quit \(root)/profile/output/savestate \\
          --save-data-backing-file \(root)/profile/cartridge.sram --save-screenshot-on-quit \(root)/profile/screenshot.png \\
          --load-time-path \(root)/profile/input/time.txt --save-time-path \(root)/profile/output/time.txt

        """
        return .init(root: root, code: trialCode, desktop: edited, launcher: Data(launcher.utf8), rom: rom, artwork: artwork, thumbnail: thumbnail)
    }
}
