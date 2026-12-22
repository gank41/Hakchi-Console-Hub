import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

@MainActor struct SNESHakchiTemporaryDirectDeliveryTests {
    @Test(.enabled(if: (ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil || ProcessInfo.processInfo.environment["HC_LOCAL_HMOD_DIRECTORY"] != nil) && ProcessInfo.processInfo.environment["HC_MENU_SIGNAL_OWNER"] != nil),
          arguments: ["valid", "direct-valid", "direct-tampered-entry", "direct-wrong-receipt", "persistent-run", "run-noexec", "nested-runtime", "wrapper-running", "wrapper-pidof-error", "wrapper-empty-success", "stale-profile", "stale-input", "bad-space", "insufficient-space", "tampered-controller", "tampered-entry", "existing-root", "truncated"])
    func stagesOnlyVerifiedFilesInTheMemoryFixture(_ fault: String) throws {
        let env = ProcessInfo.processInfo.environment
        if let only = env["HC_TEST_DIRECT_DELIVERY_SCENARIO"], !only.split(separator: ",").contains(Substring(fault)) { return }
        let modules: SNESHakchiModuleRelease.Modules
        if let directory = env["HC_LOCAL_HMOD_DIRECTORY"] {
            modules = try SNESHakchiModuleRelease.fromLocalModules(directory: URL(fileURLWithPath: directory, isDirectory: true))
        } else {
            modules = try SNESHakchiModuleRelease.fromLocalArchive(URL(fileURLWithPath: try #require(env["HC_UPSTREAM_HMOD_ARCHIVE"])))
        }
        let owner = try Data(contentsOf: URL(fileURLWithPath: try #require(env["HC_MENU_SIGNAL_OWNER"])))
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1), row = initial.rows[0]
        let special = SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [special], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
            selected: [row.game.code], structure: .init(), order: .title)
        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.hakchiModuleMenu(artwork: art), nonce = UUID(), stageChallenge = UUID()
        let inventory = SNESLibraryInventoryTests(), observed = UUID()
        let before = try inventory.parse(inventory.frame(challenge: observed), challenge: observed)
        let descriptorPlayer = BackupManifest.digest(owner) == SNESHakchiTemporaryDirectLaunch.descriptorTrialOwnerSHA256
        let version: UInt16 = descriptorPlayer ? 0x6a0d : 0x6a0c
        let loaderHash = try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: version)
        let runtimeHash = String(repeating: "b", count: 64)
        let expected = SNESStartupTrialExpectation(hwid: before.hwid, runtimeSHA256: runtimeHash, wrapperSHA256: String(repeating: "c", count: 64), deviceVersion: version, menuWrapperSHA256: String(repeating: "d", count: 64))
        let isDirect = fault.hasPrefix("direct-")
        let staged = try SNESHakchiTemporaryGameDelivery.prepare(menu: menu, code: row.game.code, nonce: nonce, expected: expected,
            challenge: stageChallenge, direct: isDirect ? .init(modules: modules, owner: owner) : nil)
        let directChallenge = UUID()
        if fault == "direct-wrong-receipt" {
            #expect(throws: (any Error).self) {
                try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner,
                    nonce: nonce, stageChallenge: stageChallenge, stageReceipt: staged.receipt + Data("wrong".utf8), expected: expected, challenge: directChallenge, directEntry: true)
            }
            return
        }
        let request = try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner,
            nonce: nonce, stageChallenge: stageChallenge, stageReceipt: staged.receipt, expected: expected, challenge: directChallenge, directEntry: isDirect)
        #expect(throws: (any Error).self) { try request.requireReceipt(Data("wrong".utf8)) }
        if fault == "valid" {
            let other = SNESStartupTrialExpectation(hwid: String(repeating: "2", count: 32), runtimeSHA256: runtimeHash,
                wrapperSHA256: String(repeating: "c", count: 64), deviceVersion: version, menuWrapperSHA256: String(repeating: "d", count: 64))
            let different = try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner,
                nonce: nonce, stageChallenge: stageChallenge, stageReceipt: staged.receipt, expected: other, challenge: directChallenge)
            #expect(request.receipt != different.receipt)
            #expect(throws: (any Error).self) { try request.requireReceipt(different.receipt) }
            #expect(!String(decoding: different.receipt, as: UTF8.self).contains(other.hwid))
        }
        let plan = request.plan, data = root.appendingPathComponent("data"), mountRoot = root.appendingPathComponent("mnt")
        let runtime = mountRoot.appendingPathComponent("swifthakchi")
        let temp = root.appendingPathComponent("temp"), run = root.appendingPathComponent("run")
        for directory in [data, runtime, temp, run] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        var pin = try SNESLibraryCopyCommandsTests().makeRuntime(root: root, data: data, runtime: runtime, fault: "valid")
        if ["wrapper-running", "wrapper-pidof-error", "wrapper-empty-success", "bad-space", "insufficient-space", "direct-valid"].contains(fault) {
            let bb = runtime.appendingPathComponent("busybox")
            var shim = try String(contentsOf: bb, encoding: .utf8)
            if fault == "wrapper-running" {
                shim = shim.replacingOccurrences(of: "pidof) if test", with: "pidof) if test \"$2\" = retroarch-clove; then printf '102\\n'; exit; fi; if test")
            } else if fault == "wrapper-pidof-error" || fault == "wrapper-empty-success" {
                let exitCode = fault == "wrapper-pidof-error" ? "2" : "0"
                shim = shim.replacingOccurrences(of: "pidof) if test", with: "pidof) if test \"$2\" = retroarch-clove; then exit " + exitCode + "; fi; if test")
            } else if fault == "direct-valid" {
                shim = shim.replacingOccurrences(of: "'%d %i %a')", with: "'%d:%i') if test \"$4\" = \"$HC_TEST_PROFILE_TARGET\"; then exec /usr/bin/stat -f '%d:%i' \"$HC_TEST_PROFILE_SOURCE\"; else exec /usr/bin/stat -f '%d:%i' \"$4\"; fi;;\n      '%d %i %a')")
                    .replacingOccurrences(of: "%h) exec /usr/bin/stat", with: "%h) case \"$4\" in \"$HC_TEST_INIT\"|\"$HC_TEST_RETURN\"|\"$HC_TEST_CONFIG\"|\"$HC_TEST_SELECTED\") printf '1\\n'; exit;; esac; exec /usr/bin/stat")
                    .replacingOccurrences(of: "readlink) if test", with: "readlink) if test \"$3\" = /proc/777/exe; then printf '%s\\n' '\(runtime.path)/ld-linux-armhf.so.3'; exit; fi; if test")
            } else {
                shim = shim.replacingOccurrences(of: "4096 76800 64000", with: fault == "bad-space" ? "4096" : "4096 76800 0")
            }
            try Data(shim.utf8).write(to: bb); pin = BackupManifest.digest(Data(shim.utf8))
            try Data((pin + "  " + bb.path + "\n").utf8).write(to: runtime.appendingPathComponent("runtime-files.sha256"))
        }
        let mounts = root.appendingPathComponent("mounts"), initialMounts = try String(contentsOf: mounts, encoding: .utf8)
        let nested = fault == "nested-runtime" ? "other \(runtime.path) ext4 rw 0 0\n" : ""
        let runOptions = fault == "run-noexec" ? "rw,noexec" : "rw"
        try Data((initialMounts + "tmpfs \(temp.path) tmpfs rw 0 0\ntmpfs \(run.path) \(fault == "persistent-run" ? "ext4" : "tmpfs") \(runOptions) 0 0\ntmpfs \(mountRoot.path) tmpfs rw 0 0\n" + nested).utf8).write(to: mounts)
        let loader = Data("#!/bin/sh\nexit 0\n".utf8); try loader.write(to: runtime.appendingPathComponent("hakchi-module-loader"))
        for (name, file) in plan.moduleFiles {
            let target = runtime.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.bytes.write(to: target)
        }
        if fault == "tampered-controller" { try Data("changed".utf8).write(to: runtime.appendingPathComponent("hakchi-module/libretro/joypad_autoconf/clovercon1.cfg")) }
        if fault == "existing-root" {
            try FileManager.default.createDirectory(at: run.appendingPathComponent("swifthakchi"), withIntermediateDirectories: false)
            try Data("keep".utf8).write(to: run.appendingPathComponent("swifthakchi/foreign"))
        }
        let game = temp.appendingPathComponent("swifthakchi-hakchi-game-" + nonce.uuidString)
        for name in ["profile/input", "profile/output"] {
            try FileManager.default.createDirectory(at: game.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        if fault == "stale-profile" { try Data("old save".utf8).write(to: game.appendingPathComponent("profile/alien3.srm")) }
        if fault == "stale-input" { try Data("old save".utf8).write(to: game.appendingPathComponent("profile/input/old")) }
        let entry = game.appendingPathComponent("menu/" + staged.game.code)
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        try staged.game.launcher.write(to: game.appendingPathComponent("launch"))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: game.appendingPathComponent("launch").path)
        try (["tampered-entry", "direct-tampered-entry"].contains(fault) ? Data("changed".utf8) : staged.game.desktop).write(to: entry.appendingPathComponent(staged.game.code + ".desktop"))
        try staged.game.artwork.write(to: entry.appendingPathComponent(staged.game.code + ".png"))
        try staged.game.thumbnail.write(to: entry.appendingPathComponent(staged.game.code + "_small.png"))
        try staged.receipt.write(to: game.appendingPathComponent("ready"))
        try #require(plan.files["compat/alien3.smc"]).bytes.write(to: game.appendingPathComponent(staged.romName))
        let script = request.script.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
            .replacingOccurrences(of: "M=/mnt", with: "M=" + mountRoot.path)
            .replacingOccurrences(of: "U=/run", with: "U=" + run.path)
            .replacingOccurrences(of: "stat -L -c '%s' \"/proc/$$/fd/7\"", with: "stat -c '%s' \"$file\"")
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).replacingOccurrences(of: "/var/lib", with: data.path)
            .replacingOccurrences(of: "/etc/clover", with: root.path).replacingOccurrences(of: "/proc/mounts", with: mounts.path)
            .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: pin)
            .replacingOccurrences(of: runtimeHash, with: BackupManifest.digest(try Data(contentsOf: runtime.appendingPathComponent("runtime-files.sha256"))))
            .replacingOccurrences(of: loaderHash, with: BackupManifest.digest(loader))
        let file = root.appendingPathComponent("stage.sh"), input = root.appendingPathComponent("body")
        try Data(script.utf8).write(to: file); try (fault == "truncated" ? Data(request.body.prefix(request.body.count / 2)) : request.body).write(to: input)
        let p = Process(), stdout = Pipe(), stderr = Pipe(), handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = [file.path]
        p.standardInput = handle; p.standardOutput = stdout; p.standardError = stderr
        try p.run(); let reply = stdout.fileHandleForReading.readDataToEndOfFile(), errors = stderr.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        if fault == "valid" || fault == "direct-valid" {
            #expect(p.terminationStatus == 0, "\(String(decoding: errors, as: UTF8.self))")
            #expect(reply == request.receipt)
            for (name, expectedFile) in plan.files {
                #expect(try Data(contentsOf: run.appendingPathComponent("swifthakchi/" + name)) == expectedFile.bytes)
            }
            if fault == "direct-valid" {
                let check = try request.inspection(received: reply, expected: expected, challenge: UUID())
                let checkScript = check.script.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
                    .replacingOccurrences(of: "M=/mnt", with: "M=" + mountRoot.path)
                    .replacingOccurrences(of: "U=/run", with: "U=" + run.path)
                    .replacingOccurrences(of: "/run/swifthakchi", with: run.appendingPathComponent("swifthakchi").path)
                    .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).replacingOccurrences(of: "/var/lib", with: data.path)
                    .replacingOccurrences(of: "/tmp/swifthakchi-hakchi-game-" + nonce.uuidString, with: game.path)
                    .replacingOccurrences(of: "/etc/clover", with: root.path).replacingOccurrences(of: "/proc/mounts", with: mounts.path)
                    .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: pin)
                    .replacingOccurrences(of: runtimeHash, with: BackupManifest.digest(try Data(contentsOf: runtime.appendingPathComponent("runtime-files.sha256"))))
                func inspect() throws -> (Int32, Data) {
                    let proc = Process(), out = Pipe(); proc.executableURL = URL(fileURLWithPath: "/bin/sh")
                    proc.arguments = ["-c", checkScript]; proc.standardOutput = out; proc.standardError = FileHandle.nullDevice
                    try proc.run(); let result = out.fileHandleForReading.readDataToEndOfFile(); proc.waitUntilExit()
                    return (proc.terminationStatus, result)
                }
                let checked = try inspect(); #expect(checked.0 == 0 && checked.1 == check.receipt)
                try FileManager.default.createDirectory(at: data.appendingPathComponent("clover/profiles/0"), withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: game.appendingPathComponent("profiles/" + staged.game.code), withIntermediateDirectories: true)
                let returnScript = try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: runtimeHash)
                let mountScript = try SNESHakchiTemporaryMount.script(nonce: nonce, runtimeSHA256: runtimeHash)
                let restartScript = try SNESHakchiTemporaryMenuRestart.script(nonce: nonce, runtimeSHA256: runtimeHash)
                for (name, content) in [("return", returnScript), ("mount", mountScript), ("restart", restartScript)] {
                    let target = game.appendingPathComponent(name); try Data(content.utf8).write(to: target)
                    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
                }
                let proof = SNESHakchiTemporaryGameHandoff.DirectProof(modules: modules, owner: owner, challenge: directChallenge, receipt: reply)
                let handoff = try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: row.game.code, nonce: nonce,
                    stageChallenge: stageChallenge, stageReceipt: staged.receipt, expected: expected, challenge: UUID(), direct: proof)
                let handoffScript = handoff.script.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
                    .replacingOccurrences(of: "M=/mnt", with: "M=" + mountRoot.path).replacingOccurrences(of: "U=/run", with: "U=" + run.path)
                    .replacingOccurrences(of: "/run/swifthakchi", with: run.appendingPathComponent("swifthakchi").path)
                    .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).replacingOccurrences(of: "/var/lib", with: data.path)
                    .replacingOccurrences(of: "/tmp/swifthakchi-hakchi-game-" + nonce.uuidString, with: game.path)
                    .replacingOccurrences(of: "/etc/clover", with: root.path).replacingOccurrences(of: "/proc/mounts", with: mounts.path)
                    .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: pin)
                    .replacingOccurrences(of: runtimeHash, with: BackupManifest.digest(try Data(contentsOf: runtime.appendingPathComponent("runtime-files.sha256"))))
                    .replacingOccurrences(of: loaderHash, with: BackupManifest.digest(loader))
                func inspectHandoff() throws -> (Int32, Data) {
                    let proc = Process(), out = Pipe(); proc.executableURL = URL(fileURLWithPath: "/bin/sh")
                    proc.arguments = ["-c", handoffScript]; proc.standardOutput = out; proc.standardError = FileHandle.nullDevice
                    try proc.run(); let result = out.fileHandleForReading.readDataToEndOfFile(); proc.waitUntilExit()
                    return (proc.terminationStatus, result)
                }
                let approved = try inspectHandoff(); #expect(approved.0 == 0 && approved.1 == handoff.receipt)
                if let armHelper = env["HC_SRAM_READER_ARM"], let hostHelper = env["HC_SRAM_READER_HOST"] {
                    let helper = try Data(contentsOf: URL(fileURLWithPath: armHelper))
                    let save = game.appendingPathComponent(descriptorPlayer ? "profile/200.srm" : "profile/alien3.srm")
                    let otherSave = game.appendingPathComponent(descriptorPlayer ? "profile/alien3.srm" : "profile/200.srm")
                    try Data("other game".utf8).write(to: otherSave)
                    try Data("abc".utf8).write(to: save)
                    #expect(throws: (any Error).self) {
                        try SNESTemporarySRAMObservation.prepare(direct: request, directReceipt: Data("wrong".utf8), helper: helper, daemonPID: 777, challenge: UUID())
                    }
                    #expect(throws: (any Error).self) {
                        try SNESTemporarySRAMObservation.prepare(direct: request, directReceipt: reply, helper: helper + Data([0]), daemonPID: 777, challenge: UUID())
                    }
                    let returned = runtime.appendingPathComponent("temporary-game-return")
                    try Data(contentsOf: game.appendingPathComponent("return")).write(to: returned)
                    let initFile = root.appendingPathComponent("temporary-init")
                    try FileManager.default.linkItem(at: returned, to: initFile)
                    let template = runtime.appendingPathComponent("mcp-template"), selected = runtime.appendingPathComponent("mcp-selected")
                    try Data("GamesFolder = /usr/share/games\n".utf8).write(to: template)
                    try Data(("GamesFolder = " + game.path + "/menu\n").utf8).write(to: selected)
                    let config = root.appendingPathComponent("temporary-config")
                    try FileManager.default.linkItem(at: selected, to: config)
                    try Data("777\n".utf8).write(to: runtime.appendingPathComponent("daemon.pid"))
                    try Data("OWNER_START\nPOWER_READY\nWAIT_BEGIN\nWAIT_DONE\nGAME_STARTED\nSIGNAL_RECEIVED\nTRANSITION_BEGIN\nGAME_REAPED\nTRANSITION_FINISH\nOWNER_RETURN\n".utf8).write(to: run.appendingPathComponent("swifthakchi/trial-owner-lifecycle"))
                    let profileTarget = data.appendingPathComponent("clover/profiles/0")
                    let priorMounts = try String(contentsOf: mounts, encoding: .utf8)
                    let temporaryMounts = "tmpfs \(profileTarget.path) tmpfs rw 0 0\ntmpfs \(initFile.path) tmpfs rw 0 0\ntmpfs \(initFile.path) tmpfs rw 0 0\ntmpfs \(config.path) tmpfs rw 0 0\n"
                    try Data((priorMounts + temporaryMounts).utf8).write(to: mounts)
                    let observation = try SNESTemporarySRAMObservation.prepare(direct: request, directReceipt: reply,
                                                                                  helper: helper, daemonPID: 777, challenge: UUID())
                    let input = root.appendingPathComponent("sram-reader-input")
                    try observation.body.write(to: input)
                    let command = observation.script.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
                        .replacingOccurrences(of: "M=/mnt", with: "M=" + mountRoot.path)
                        .replacingOccurrences(of: "U=/run", with: "U=" + run.path)
                        .replacingOccurrences(of: "/etc/init.d/S81clover-mcp", with: initFile.path)
                        .replacingOccurrences(of: "/usr/share/applications/clover-mcp.desktop", with: config.path)
                        .replacingOccurrences(of: "/run/swifthakchi", with: run.appendingPathComponent("swifthakchi").path)
                        .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).replacingOccurrences(of: "/var/lib", with: data.path)
                        .replacingOccurrences(of: "/tmp/swifthakchi-hakchi-game-" + nonce.uuidString, with: game.path)
                        .replacingOccurrences(of: "/etc/clover", with: root.path).replacingOccurrences(of: "/proc/mounts", with: mounts.path)
                        .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: pin)
                        .replacingOccurrences(of: runtimeHash, with: BackupManifest.digest(try Data(contentsOf: runtime.appendingPathComponent("runtime-files.sha256"))))
                        .replacingOccurrences(of: SNESMenuAdapterScripts.mcpDesktopSHA256, with: BackupManifest.digest(try Data(contentsOf: template)))
                        .replacingOccurrences(of: "stat -L -c '%s' \"/proc/$$/fd/7\"", with: "stat -c '%s' \"$target\"")
                        .replacingOccurrences(of: #"output=$("$target" "#, with: #"output=$("$HC_TEST_SRAM_HELPER" "#)
                    var processEnvironment = ProcessInfo.processInfo.environment
                    processEnvironment["HC_TEST_SRAM_HELPER"] = hostHelper; processEnvironment["HC_PROFILE_TEST_ROOT"] = temp.path
                    processEnvironment["HC_TEST_PROFILE_TARGET"] = profileTarget.path; processEnvironment["HC_TEST_PROFILE_SOURCE"] = game.appendingPathComponent("profiles").path
                    processEnvironment["HC_TEST_INIT"] = initFile.path; processEnvironment["HC_TEST_RETURN"] = returned.path
                    processEnvironment["HC_TEST_CONFIG"] = config.path; processEnvironment["HC_TEST_SELECTED"] = selected.path
                    func runObservation() throws -> (Int32, Data, Data) {
                        let p = Process(), out = Pipe(), errors = Pipe(), handle = try FileHandle(forReadingFrom: input)
                        defer { try? handle.close() }
                        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", command]
                        p.environment = processEnvironment; p.standardInput = handle; p.standardOutput = out; p.standardError = errors
                        try p.run(); let response = out.fileHandleForReading.readDataToEndOfFile(); let diagnostic = errors.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
                        return (p.terminationStatus, response, diagnostic)
                    }
                    let (exit, response, diagnostic) = try runObservation()
                    #expect(exit == 0, "\(String(decoding: diagnostic, as: UTF8.self))")
                    #expect(try observation.parse(response) == .init(size: 3, sha256: BackupManifest.digest(Data("abc".utf8))))
                    #expect(try Data(contentsOf: save) == Data("abc".utf8))
                    try FileManager.default.removeItem(at: run.appendingPathComponent("swifthakchi/sram-observer-" + observation.challenge.uuidString))
                    try Data(priorMounts.utf8).write(to: mounts)
                    let (badMount, badMountOutput, _) = try runObservation()
                    #expect(badMount != 0 && badMountOutput.isEmpty)
                    try Data((priorMounts + temporaryMounts).utf8).write(to: mounts)
                    try Data("OWNER_START\n".utf8).write(to: run.appendingPathComponent("swifthakchi/trial-owner-lifecycle"))
                    let (badLifecycle, badLifecycleOutput, _) = try runObservation()
                    #expect(badLifecycle != 0 && badLifecycleOutput.isEmpty)
                    try FileManager.default.removeItem(at: otherSave)
                    try FileManager.default.removeItem(at: save)
                    try Data(priorMounts.utf8).write(to: mounts)
                }
                try Data("changed".utf8).write(to: game.appendingPathComponent("launch"))
                let wrongLauncher = try inspectHandoff(); #expect(wrongLauncher.0 != 0 && wrongLauncher.1.isEmpty)
                try staged.game.launcher.write(to: game.appendingPathComponent("launch"))
                try Data("changed".utf8).write(to: run.appendingPathComponent("swifthakchi/compat/retroarch.cfg"))
                let wrongPlayer = try inspectHandoff(); #expect(wrongPlayer.0 != 0 && wrongPlayer.1.isEmpty)
                let changed = try inspect(); #expect(changed.0 != 0 && changed.1.isEmpty)
                try #require(plan.files["compat/retroarch.cfg"]).bytes.write(to: run.appendingPathComponent("swifthakchi/compat/retroarch.cfg"))
                let mountsBefore = try String(contentsOf: mounts, encoding: .utf8)
                let readOnly = mountsBefore.replacingOccurrences(of: "tmpfs \(run.path) tmpfs rw 0 0", with: "tmpfs \(run.path) tmpfs ro 0 0")
                try Data(readOnly.utf8).write(to: mounts)
                let remounted = try inspect(); #expect(remounted.0 != 0 && remounted.1.isEmpty)
            }
        } else {
            #expect(p.terminationStatus != 0 && reply.isEmpty)
            if fault == "existing-root" { #expect(try Data(contentsOf: run.appendingPathComponent("swifthakchi/foreign")) == Data("keep".utf8)) }
        }
        #expect(!FileManager.default.fileExists(atPath: data.appendingPathComponent("swifthakchi").path))
    }
}
