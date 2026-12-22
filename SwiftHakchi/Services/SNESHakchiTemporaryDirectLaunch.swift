import Foundation
import SwiftHakchiCore

/// Offline inputs for a disposable, two-launch RESET and save-reload experiment. The older
/// signal-aware owner has fixed paths under /run/swifthakchi/compat. Preparing
/// these bytes neither stages them nor authorizes a boot or persistent saves.
enum SNESHakchiTemporaryDirectLaunch {
    // Separate RAM-only experiment; this is not the installed sync owner.
    static let descriptorTrialOwnerSHA256 = "d45f6a605983fb03d222435083e657607fccfa1fb5f37ae2aa3a6b414561570d"
    static let priorDescriptorTrialOwnerSHA256 = "15434c1f96811e406c5d4813b8400976aee0a4082031eb19b70de190ced3a7bd"

    static func isDescriptorOwner(_ digest: String) -> Bool {
        digest == descriptorTrialOwnerSHA256 || digest == priorDescriptorTrialOwnerSHA256
    }
    static func validateOwner(_ owner: Data) throws {
        let digest = BackupManifest.digest(owner)
        guard (owner.count == 43_264 && digest == SNESRAMMenuSignalTrialBuilder.ownerSHA256) ||
                (owner.count == 59_872 && digest == priorDescriptorTrialOwnerSHA256) ||
                (owner.count == 60_832 && digest == descriptorTrialOwnerSHA256) else { throw SNESLibraryMenu.failure() }
        let elf = try ARMRuntimeELF(data: owner)
        guard elf.type == 2, elf.interpreter == nil, elf.dependencies.isEmpty else { throw SNESLibraryMenu.failure() }
    }

    enum BundledOwner: String { case original = "bundled", descriptor = "bundled-descriptor" }

    /// Both players use a separate temporary profile. The original remains
    /// the default for previously prepared diagnostic commands.
    static func bundledOwner(_ selection: BundledOwner = .original) throws -> Data {
        let name = selection == .original ? "trial-menu-owner" : "descriptor-trial-owner"
        let digest = selection == .original ? SNESRAMMenuSignalTrialBuilder.ownerSHA256 : descriptorTrialOwnerSHA256
        guard let url = Bundle.appBundle.url(forResource: name, withExtension: nil,
                                             subdirectory: "SNESCompatibilityDirectOwner") else { throw SNESLibraryMenu.failure() }
        let bytes = try RecoveryMaterialReader.readFile(at: url, maximumBytes: 60_832)
        guard BackupManifest.digest(bytes) == digest else { throw SNESLibraryMenu.failure() }
        try validateOwner(bytes)
        return bytes
    }
    struct Plan: Sendable {
        let gameRoot: String, gameCode: String
        /// These paths require independent tmpfs and live-asset verification.
        let runRoot: String, moduleRoot: String
        let configuration: SNESHakchiTemporaryDirectFrontend.Configuration
        let displayMode: String?
        let files: [String: SNESHakchiModuleRuntime.File]
        /// The live staging step must verify these exact module files as well.
        let moduleFiles: [String: SNESHakchiModuleRuntime.File]
    }

    static func prepare(menu: SNESLibraryMenu, code: String, modules: SNESHakchiModuleRelease.Modules,
                        owner: Data, nonce: UUID, displayMode: String? = nil, deviceVersion: UInt16 = 0x6a0c) throws -> Plan {
        try validateOwner(owner)
        let game = try SNESHakchiTemporaryGame.prepare(menu: menu, code: code, nonce: nonce)
        let runtime: SNESHakchiModuleRuntime.Prepared
        switch deviceVersion {
        case 0x6a0c: runtime = try SNESHakchiModuleRuntime.prepare(modules)
        case 0x6a0d: runtime = try SNESHakchiModuleRuntime.prepareSavePublicationCandidate(modules)
        default: throw SNESLibraryMenu.failure()
        }
        guard let frontend = runtime.files["hakchi-module/bin/retroarch"], frontend.executable,
              let core = runtime.files["hakchi-module/libretro/core/snes9x2010_libretro.so"], core.executable else { throw SNESLibraryMenu.failure() }
        let base = try SNESHakchiTemporaryDirectFrontend.prepare(runtime: runtime, nonce: nonce)
        let display = try displayMode.map { try SNESHakchiTemporaryDirectFrontend.prepareDisplay(runtime: runtime, base: base, nonce: nonce, mode: $0) }
        let configuration = SNESHakchiTemporaryDirectFrontend.Configuration(home: base.home, profile: base.profile,
            configuration: display?.configuration ?? base.configuration, environment: base.environment, controllerSHA256: base.controllerSHA256)
        guard configuration.profile == game.root + "/profile" else { throw SNESLibraryMenu.failure() }
        var files: [String: SNESHakchiModuleRuntime.File] = [
            "compat/trial-menu-owner": .init(bytes: owner, executable: true),
            "compat/retroarch": frontend,
            "compat/snes9x2010_libretro.so": core,
            "compat/retroarch.cfg": .init(bytes: configuration.configuration, executable: false),
            // This fixed filename is the one used by the old one-game owner;
            // the bytes come from the selected, reviewed library game.
            "compat/alien3.smc": .init(bytes: game.rom, executable: false)
        ]
        if let display {
            guard display.overlayPath == "/run/swifthakchi/compat/display-" + nonce.uuidString + ".cfg" else { throw SNESLibraryMenu.failure() }
            files["compat/display-" + nonce.uuidString + ".cfg"] = .init(bytes: display.overlay, executable: false)
            if let image = display.scanlines, let path = display.scanlinesPath {
                guard path == "/run/swifthakchi/compat/scanlines-" + nonce.uuidString + ".png" else { throw SNESLibraryMenu.failure() }
                files["compat/scanlines-" + nonce.uuidString + ".png"] = .init(bytes: image, executable: false)
            } else if display.scanlines != nil || display.scanlinesPath != nil { throw SNESLibraryMenu.failure() }
        }
        // Do not expose game.launcher here: that is the separate upstream
        // shell route, which produced C7. A direct FD adapter is still needed.
        return Plan(gameRoot: game.root, gameCode: game.code, runRoot: "/run/swifthakchi",
                    moduleRoot: SNESHakchiModuleRuntime.root, configuration: configuration, displayMode: displayMode, files: files, moduleFiles: runtime.files)
    }
}
