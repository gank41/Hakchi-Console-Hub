import Foundation
import SwiftHakchiCore

/// Offline configuration for a disposable direct-frontend experiment. This
/// does not stage files, start a game, or authorize any console operation.
enum SNESHakchiTemporaryDirectFrontend {
    private static let sourceConfigurationSHA256 = "e68c245074a636e9d7f2142bb7ee6224963b36ed6bc38ca68b68a6389c6141fb"
    struct Configuration: Sendable {
        let home: String, profile: String, configuration: Data
        /// Must replace the inherited environment when starting the frontend.
        let environment: [String: String]
        /// The live staging step must independently check these mutable assets.
        let controllerSHA256: [String: String]
    }

    /// A per-session rendering configuration derived from the pinned Hakchi
    /// presets. The caller must stage both files in private RAM and select the
    /// configuration matching the manager's option before launching. This
    /// does not handle decorative frames or enable a console launch.
    struct DisplayConfiguration: Sendable {
        let configuration: Data, overlay: Data, overlayPath: String
        let scanlines: Data?, scanlinesPath: String?
    }

    private static func replaceValues(_ bytes: Data, replacements: [String: (String, String)]) throws -> Data {
        guard bytes.count <= 262144, let text = String(data: bytes, encoding: .utf8) else { throw SNESLibraryMenu.failure() }
        var seen: [String: Int] = [:], output: [String] = []
        for line in text.components(separatedBy: "\n") {
            guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("#include") else { throw SNESLibraryMenu.failure() }
            guard let equals = line.firstIndex(of: "=") else { output.append(line); continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard let (expected, replacement) = replacements[key] else { output.append(line); continue }
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            seen[key, default: 0] += 1
            guard value == "\"" + expected + "\"" else { throw SNESLibraryMenu.failure() }
            output.append(key + " = \"" + replacement + "\"")
        }
        guard replacements.keys.allSatisfy({ seen[$0] == 1 }) else { throw SNESLibraryMenu.failure() }
        return Data(output.joined(separator: "\n").utf8)
    }

    static func prepareDisplay(runtime: SNESHakchiModuleRuntime.Prepared, base: Configuration, nonce: UUID, mode: String) throws -> DisplayConfiguration {
        try display(runtime: runtime, base: base, mode: mode,
                    overlayPath: "/run/swifthakchi/compat/display-" + nonce.uuidString + ".cfg",
                    scanlinesPath: "/run/swifthakchi/compat/scanlines-" + nonce.uuidString + ".png")
    }

    static func moduleDisplay(runtime: SNESHakchiModuleRuntime.Prepared, base: Configuration, mode: String) throws -> DisplayConfiguration {
        try display(runtime: runtime, base: base, mode: mode,
                    overlayPath: SNESHakchiModuleRuntime.root + "/bin/direct-overlay-" + mode + ".cfg",
                    scanlinesPath: SNESHakchiModuleRuntime.root + "/libretro/.config/retroarch/overlay/scanlines.png")
    }

    private static func display(runtime: SNESHakchiModuleRuntime.Prepared, base: Configuration, mode: String,
                                overlayPath: String, scanlinesPath: String) throws -> DisplayConfiguration {
        let preset: String
        switch mode {
        case "pixel-perfect": preset = "ppu"
        case "keep-aspect-ratio": preset = "gpu720"
        case "crt-filter": preset = "crt720"
        default: throw SNESLibraryMenu.failure()
        }
        let root = "hakchi-module/libretro/"
        func setting(_ suffix: String, allowed: Set<String>) throws -> String {
            guard let data = runtime.files[root + preset + "." + suffix]?.bytes, data.count <= 16,
                  let text = String(data: data, encoding: .utf8) else { throw SNESLibraryMenu.failure() }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard allowed.contains(value) else { throw SNESLibraryMenu.failure() }
            return value
        }
        let smooth = try setting("smooth", allowed: ["true", "false"])
        let ratio = try setting("ratio", allowed: Set((0...32).map(String.init)))
        let enabled = try setting("overlay", allowed: ["true", "false"])
        let overlayName = root + ".config/retroarch/overlay/scanlines.cfg"
        guard let sourceOverlay = runtime.files[overlayName]?.bytes,
              let sourceScanlines = runtime.files[root + ".config/retroarch/overlay/scanlines.png"]?.bytes,
              !sourceScanlines.isEmpty else { throw SNESLibraryMenu.failure() }
        let scanlines = mode == "crt-filter" ? scanlinesPath : ""
        let overlay = try replaceValues(sourceOverlay, replacements: [
            "overlay0_overlay": ("", scanlines), "overlay0_desc0_overlay": ("", "")
        ])
        let config = try replaceValues(base.configuration, replacements: [
            "video_smooth": ("true", smooth), "aspect_ratio_index": ("22", ratio),
            "input_overlay_enable": ("true", enabled),
            "input_overlay": ("~/.config/retroarch/overlay/scanlines.cfg", overlayPath)
        ])
        return .init(configuration: config, overlay: overlay, overlayPath: overlayPath,
                     scanlines: scanlines.isEmpty ? nil : sourceScanlines, scanlinesPath: scanlines.isEmpty ? nil : scanlines)
    }

    private static func configure(_ input: Data, expectedSHA256: String, nonce: UUID) throws -> Configuration {
        try configure(input, expectedSHA256: expectedSHA256, profile: "/tmp/swifthakchi-hakchi-game-" + nonce.uuidString + "/profile")
    }

    /// The direct owner supplies a private descriptor-backed directory at each launch.
    /// Unused base paths must never default to the shared native save cache.
    static func moduleBaseConfiguration(_ input: Data) throws -> Configuration {
        try configure(input, expectedSHA256: sourceConfigurationSHA256, profile: "/dev/null")
    }

    private static func configure(_ input: Data, expectedSHA256: String, profile: String) throws -> Configuration {
        guard input.count <= 262144, SNESDataSnapshotChunk.isDigest(expectedSHA256),
              BackupManifest.digest(input) == expectedSHA256,
              let text = String(data: input, encoding: .utf8) else { throw SNESLibraryMenu.failure() }
        let home = SNESHakchiModuleRuntime.root + "/libretro"
        let paths: Set<String> = ["screenshot_directory", "savefile_directory", "savestate_directory", "cache_directory"]
        let booleans: Set<String> = ["savestate_auto_save", "savestate_auto_load", "config_save_on_exit", "auto_overrides_enable", "history_list_enable"]
        var seen = [String: Int](), lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("#include") else { throw SNESLibraryMenu.failure() }
            guard let equals = line.firstIndex(of: "=") else { lines.append(line); continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if paths.contains(key) {
                seen[key, default: 0] += 1
                if key == "screenshot_directory", value == "\"~/.config/retroarch/screenshots\"" { continue }
                guard value == "\"/var/cache/swifthakchi-hmod\"" else { throw SNESLibraryMenu.failure() }
                lines.append(key + " = \"" + profile + "\"")
            } else if booleans.contains(key) {
                seen[key, default: 0] += 1
                guard value == "\"true\"" else { throw SNESLibraryMenu.failure() }
                lines.append(key + " = \"false\"")
            } else if key == "joypad_autoconfig_dir" {
                seen[key, default: 0] += 1
                guard value == "\"~/joypad_autoconf\"" else { throw SNESLibraryMenu.failure() }
                lines.append(line)
            } else if key == "autosave_interval" {
                // Keep the upstream trial's periodic SRAM writes in RAM. This
                // does not establish that shutdown or persistent saves work.
                seen[key, default: 0] += 1
                guard value == "\"10\"" else { throw SNESLibraryMenu.failure() }
                lines.append(line)
            } else { lines.append(line) }
        }
        guard seen["screenshot_directory"] == 2, seen["joypad_autoconfig_dir"] == 1,
              seen["autosave_interval"] == 1,
              paths.subtracting(["screenshot_directory"]).allSatisfy({ seen[$0] == 1 }),
              booleans.allSatisfy({ seen[$0] == 1 }) else { throw SNESLibraryMenu.failure() }
        let output = lines.joined(separator: "\n")
        guard !output.contains("/var/cache/swifthakchi-hmod"),
              output.components(separatedBy: "screenshot_directory = ").count == 2 else { throw SNESLibraryMenu.failure() }
        let environment = ["HOME": home, "XDG_CONFIG_HOME": home + "/.config", "XDG_CACHE_HOME": profile,
                           "XDG_DATA_HOME": profile, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                           "USER": "root", "LANG": "C", "LC_ALL": "C", "MALI_NOCLEAR": "1"]
        return Configuration(home: home, profile: profile, configuration: Data(output.utf8), environment: environment, controllerSHA256: [:])
    }

    #if DEBUG
    /// Exercises malformed fixtures without exposing an unpinned configuration
    /// entry point in the release build.
    static func configureFixture(_ input: Data, expectedSHA256: String, nonce: UUID) throws -> Configuration {
        try configure(input, expectedSHA256: expectedSHA256, nonce: nonce)
    }
    #endif

    /// Uses only the already-pinned upstream module and its verified archive.
    static func prepare(runtime: SNESHakchiModuleRuntime.Prepared, nonce: UUID) throws -> Configuration {
        guard let config = runtime.files["hakchi-module/libretro/retroarch.cfg"],
              config.sha256 == sourceConfigurationSHA256 else { throw SNESLibraryMenu.failure() }
        var controllers: [String: String] = [:]
        for name in ["clovercon1.cfg", "clovercon2.cfg"] {
            guard let file = runtime.files["hakchi-module/libretro/joypad_autoconf/" + name] else { throw SNESLibraryMenu.failure() }
            controllers[name] = file.sha256
        }
        let result = try configure(config.bytes, expectedSHA256: config.sha256, nonce: nonce)
        return Configuration(home: result.home, profile: result.profile, configuration: result.configuration,
                             environment: result.environment, controllerSHA256: controllers)
    }
}
