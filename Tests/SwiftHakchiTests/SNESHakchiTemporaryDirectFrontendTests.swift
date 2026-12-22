import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

struct SNESHakchiTemporaryDirectFrontendTests {
    #if DEBUG
    private let fixture = Data(#"""
    joypad_autoconfig_dir = "~/joypad_autoconf"
    screenshot_directory = "/var/cache/swifthakchi-hmod"
    screenshot_directory = "~/.config/retroarch/screenshots"
    savefile_directory = "/var/cache/swifthakchi-hmod"
    savestate_directory = "/var/cache/swifthakchi-hmod"
    cache_directory = "/var/cache/swifthakchi-hmod"
    savestate_auto_save = "true"
    savestate_auto_load = "true"
    config_save_on_exit = "true"
    auto_overrides_enable = "true"
    history_list_enable = "true"
    autosave_interval = "10"
    """#.utf8)

    @Test func confinesTrialSavePathsAndKeepsControllerMapping() throws {
        let nonce = UUID()
        let prepared = try SNESHakchiTemporaryDirectFrontend.configureFixture(fixture, expectedSHA256: BackupManifest.digest(fixture), nonce: nonce)
        let text = try #require(String(data: prepared.configuration, encoding: .utf8))
        let profile = "/tmp/swifthakchi-hakchi-game-" + nonce.uuidString + "/profile"
        #expect(prepared.home == "/mnt/swifthakchi/hakchi-module/libretro")
        #expect(prepared.profile == profile)
        #expect(prepared.environment["HOME"] == prepared.home)
        #expect(prepared.environment["XDG_CONFIG_HOME"] == prepared.home + "/.config")
        #expect(prepared.environment["XDG_CACHE_HOME"] == profile)
        #expect(prepared.environment["XDG_DATA_HOME"] == profile)
        #expect(prepared.environment["LD_PRELOAD"] == nil)
        for key in ["screenshot_directory", "savefile_directory", "savestate_directory", "cache_directory"] {
            #expect(text.contains(key + " = \"" + profile + "\""))
            #expect(text.components(separatedBy: key + " = ").count == 2)
        }
        #expect(text.contains("joypad_autoconfig_dir = \"~/joypad_autoconf\""))
        for key in ["savestate_auto_save", "savestate_auto_load", "config_save_on_exit", "auto_overrides_enable", "history_list_enable"] { #expect(text.contains(key + " = \"false\"")) }
        #expect(!text.contains("/var/cache/swifthakchi-hmod"))
        #expect(text.components(separatedBy: "autosave_interval = \"10\"").count == 2)
    }

    @Test func rejectsChangedOrAmbiguousConfiguration() {
        let nonce = UUID(), expected = BackupManifest.digest(fixture)
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectFrontend.configureFixture(fixture + Data("changed".utf8), expectedSHA256: expected, nonce: nonce) }
        let duplicate = fixture + Data("\nsavefile_directory = \"/var/cache/swifthakchi-hmod\"\n".utf8)
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectFrontend.configureFixture(duplicate, expectedSHA256: BackupManifest.digest(duplicate), nonce: nonce) }
        let conflicting = fixture + Data("\nsavefile_directory = \"/other\"\n".utf8)
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectFrontend.configureFixture(conflicting, expectedSHA256: BackupManifest.digest(conflicting), nonce: nonce) }
        let prepended = Data("savefile_directory = \"/other\"\n".utf8) + fixture
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectFrontend.configureFixture(prepended, expectedSHA256: BackupManifest.digest(prepended), nonce: nonce) }
        let comment = Data("# savefile_directory = \"/other\"\n".utf8) + fixture
        #expect(throws: Never.self) { try SNESHakchiTemporaryDirectFrontend.configureFixture(comment, expectedSHA256: BackupManifest.digest(comment), nonce: nonce) }
        let include = Data("#include \"/other.cfg\"\n".utf8) + fixture
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectFrontend.configureFixture(include, expectedSHA256: BackupManifest.digest(include), nonce: nonce) }
        let missing = Data(String(decoding: fixture, as: UTF8.self).replacingOccurrences(of: "joypad_autoconfig_dir", with: "missing_mapping").utf8)
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectFrontend.configureFixture(missing, expectedSHA256: BackupManifest.digest(missing), nonce: nonce) }
        for value in ["0", "60", "invalid"] {
            let altered = Data(String(decoding: fixture, as: UTF8.self).replacingOccurrences(of: "autosave_interval = \"10\"", with: "autosave_interval = \"\(value)\"").utf8)
            #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectFrontend.configureFixture(altered, expectedSHA256: BackupManifest.digest(altered), nonce: nonce) }
        }
        let duplicateAutosave = fixture + Data("\nautosave_interval = \"0\"\n".utf8)
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectFrontend.configureFixture(duplicateAutosave, expectedSHA256: BackupManifest.digest(duplicateAutosave), nonce: nonce) }
        let absentAutosave = Data(String(decoding: fixture, as: UTF8.self).replacingOccurrences(of: "autosave_interval = \"10\"", with: "").utf8)
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectFrontend.configureFixture(absentAutosave, expectedSHA256: BackupManifest.digest(absentAutosave), nonce: nonce) }
    }
    #endif

    private static var hasLocalModules: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["HC_LOCAL_HMOD_DIRECTORY"] != nil || env["HC_UPSTREAM_HMOD_ARCHIVE"] != nil
    }

    private func verifiedRuntime() throws -> SNESHakchiModuleRuntime.Prepared {
        let env = ProcessInfo.processInfo.environment
        if let path = env["HC_LOCAL_HMOD_DIRECTORY"] {
            return try SNESHakchiModuleRuntime.prepare(SNESHakchiModuleRelease.fromLocalModules(directory: URL(fileURLWithPath: path, isDirectory: true)))
        }
        let path = try #require(env["HC_UPSTREAM_HMOD_ARCHIVE"])
        return try SNESHakchiModuleRuntime.prepare(SNESHakchiModuleRelease.fromLocalArchive(URL(fileURLWithPath: path)))
    }

    @Test(.enabled(if: SNESHakchiTemporaryDirectFrontendTests.hasLocalModules))
    func verifiedHakchiPackageProducesRAMOnlyConfiguration() throws {
        let runtime = try verifiedRuntime()
        let prepared = try SNESHakchiTemporaryDirectFrontend.prepare(runtime: runtime, nonce: UUID())
        let text = try #require(String(data: prepared.configuration, encoding: .utf8))
        #expect(Set(prepared.controllerSHA256.keys) == ["clovercon1.cfg", "clovercon2.cfg"])
        #expect(prepared.controllerSHA256.values.allSatisfy { $0.count == 64 })
        #expect(text.contains("joypad_autoconfig_dir = \"~/joypad_autoconf\""))
        #expect(!text.contains("/var/cache/swifthakchi-hmod"))
        #expect(text.contains("savestate_auto_save = \"false\""))
        #expect(text.contains("auto_overrides_enable = \"false\""))
        #expect(text.contains("history_list_enable = \"false\""))
        #expect(text.components(separatedBy: "autosave_interval = \"10\"").count == 2)
        #expect(text.components(separatedBy: "screenshot_directory = ").count == 2)
    }

    @Test(.enabled(if: SNESHakchiTemporaryDirectFrontendTests.hasLocalModules))
    func displayModesUsePinnedHakchiPresetsWithoutChangingSharedConfiguration() throws {
        let runtime = try verifiedRuntime()
        let nonce = UUID()
        let original = try SNESHakchiTemporaryDirectFrontend.prepare(runtime: runtime, nonce: nonce)
        let cases: [(String, String, String, Bool)] = [
            ("pixel-perfect", "false", "14", false),
            ("keep-aspect-ratio", "false", "22", false),
            ("crt-filter", "true", "22", true)
        ]
        for (mode, smooth, ratio, scanlines) in cases {
            let result = try SNESHakchiTemporaryDirectFrontend.prepareDisplay(runtime: runtime, base: original, nonce: nonce, mode: mode)
            let config = try #require(String(data: result.configuration, encoding: .utf8))
            let overlay = try #require(String(data: result.overlay, encoding: .utf8))
            #expect(config.contains("video_smooth = \"\(smooth)\""))
            #expect(config.contains("aspect_ratio_index = \"\(ratio)\""))
            #expect(config.contains("input_overlay_enable = \"true\""))
            #expect(config.contains("input_overlay = \"\(result.overlayPath)\""))
            #expect(result.overlayPath.hasPrefix("/run/swifthakchi/compat/"))
            #expect(overlay.contains(scanlines ? "overlay0_overlay = \"/run/swifthakchi/compat/scanlines-\(nonce.uuidString).png\"" : "overlay0_overlay = \"\""))
            #expect((result.scanlines != nil) == scanlines && (result.scanlinesPath != nil) == scanlines)
            #expect(overlay.contains("overlay0_desc0_overlay = \"\""))
            #expect(config.contains("savefile_directory = \"\(original.profile)\""))
        }
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectFrontend.prepareDisplay(runtime: runtime, base: original, nonce: nonce, mode: "unknown") }
        #expect(try SNESHakchiTemporaryDirectFrontend.prepare(runtime: runtime, nonce: nonce).configuration == original.configuration)
    }
}
