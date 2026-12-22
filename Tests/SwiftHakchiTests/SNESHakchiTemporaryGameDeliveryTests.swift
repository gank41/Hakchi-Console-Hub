import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

@MainActor struct SNESHakchiTemporaryGameDeliveryTests {
    @Test(arguments: [false, true], ["valid", "damaged", "truncated", "persistent-tmp", "profile-collision", "profile-symlink", "existing-folder"])
    func stagesReviewedGameOnlyInMemory(_ corrected: Bool, _ fault: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1), row = initial.rows[0]
        let special = SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [special], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
            selected: [row.game.code], structure: .init(), order: .title)
        let art = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.hakchiModuleMenu(artwork: art), nonce = UUID(), challenge = UUID()
        let fixture = SNESLibraryInventoryTests(), observed = UUID(), before = try fixture.parse(fixture.frame(challenge: observed), challenge: observed)
        let runtimeHash = String(repeating: "b", count: 64)
        let expected = SNESStartupTrialExpectation(hwid: before.hwid, runtimeSHA256: runtimeHash, wrapperSHA256: String(repeating: "c", count: 64), deviceVersion: corrected ? 0x6a0d : 0x6a0c, menuWrapperSHA256: String(repeating: "d", count: 64))
        let loaderSHA = try SNESHakchiModuleRuntime.temporaryLoaderSHA(deviceVersion: expected.deviceVersion)
        let request = try SNESHakchiTemporaryGameDelivery.prepare(menu: menu, code: row.game.code, nonce: nonce, expected: expected, challenge: challenge)
        try request.requireReceipt(request.receipt)
        #expect(throws: (any Error).self) { try request.requireReceipt(request.receipt + Data("extra".utf8)) }
        let staged = try request.staged(from: request.receipt)
        #expect(staged.challenge == challenge && staged.receipt == request.receipt && staged.game.code == request.game.code)
        #expect(throws: (any Error).self) { try request.staged(from: Data("bad".utf8)) }
        let data = root.appendingPathComponent("data"), runtime = root.appendingPathComponent("runtime"), temp = root.appendingPathComponent("temp")
        let profiles = data.appendingPathComponent("clover/profiles/0")
        for directory in [data, runtime, temp, profiles] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let sentinel = Data("existing profile".utf8), settings = data.appendingPathComponent("clover/settings.json")
        try sentinel.write(to: settings)
        let pin = try SNESLibraryCopyCommandsTests().makeRuntime(root: root, data: data, runtime: runtime, fault: "valid")
        let mounts = root.appendingPathComponent("mounts"), previous = try String(contentsOf: mounts, encoding: .utf8)
        try Data((previous + "tmpfs \(temp.path) \(fault == "persistent-tmp" ? "ext4" : "tmpfs") rw 0 0\n").utf8).write(to: mounts)
        let loader = Data("#!/bin/sh\nexit 0\n".utf8)
        try loader.write(to: runtime.appendingPathComponent("hakchi-module-loader"))
        let game = request.game, directory = temp.appendingPathComponent("swifthakchi-hakchi-game-" + nonce.uuidString)
        if fault == "profile-collision" { try FileManager.default.createDirectory(at: profiles.appendingPathComponent(game.code), withIntermediateDirectories: false) }
        if fault == "profile-symlink" { try FileManager.default.createSymbolicLink(at: profiles.appendingPathComponent(game.code), withDestinationURL: root.appendingPathComponent("missing")) }
        if fault == "existing-folder" { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false); try sentinel.write(to: directory.appendingPathComponent("foreign")) }
        let script = request.script.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
            .replacingOccurrences(of: "stat -L -c '%s' \"/proc/$$/fd/7\"", with: "stat -c '%s' \"$file\"")
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).replacingOccurrences(of: "/var/lib", with: data.path)
            .replacingOccurrences(of: "/etc/clover", with: root.path).replacingOccurrences(of: "/proc/mounts", with: mounts.path)
            .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: pin)
            .replacingOccurrences(of: runtimeHash, with: BackupManifest.digest(try Data(contentsOf: runtime.appendingPathComponent("runtime-files.sha256"))))
            .replacingOccurrences(of: loaderSHA, with: BackupManifest.digest(loader))
        let command = root.appendingPathComponent("stage.sh"), input = root.appendingPathComponent("input")
        try Data(script.utf8).write(to: command)
        var bytes = fault == "truncated" ? Data(request.body.prefix(request.body.count / 2)) : request.body
        if fault == "damaged" { bytes[0] ^= 1 }
        try bytes.write(to: input)
        let p = Process(), stdin = try FileHandle(forReadingFrom: input), stdout = Pipe(), stderr = Pipe()
        defer { try? stdin.close() }
        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = [command.path]
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = stderr
        try p.run(); let deadline = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: deadline); defer { deadline.cancel() }
        let reply = stdout.fileHandleForReading.readDataToEndOfFile(), errors = stderr.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        #expect(try Data(contentsOf: settings) == sentinel)
        if fault == "valid" {
            #expect(p.terminationStatus == 0, "\(String(decoding: errors, as: UTF8.self))")
            #expect(reply == request.receipt)
            #expect(try Data(contentsOf: directory.appendingPathComponent("menu/" + game.code + "/" + game.code + ".desktop")) == game.desktop)
            #expect(try Data(contentsOf: directory.appendingPathComponent("launch")) == game.launcher)
            let returnScript = try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: runtimeHash)
            #expect(try Data(contentsOf: directory.appendingPathComponent("return")) == Data(returnScript.utf8))
            let mountScript = try SNESHakchiTemporaryMount.script(nonce: nonce, runtimeSHA256: runtimeHash)
            #expect(try Data(contentsOf: directory.appendingPathComponent("mount")) == Data(mountScript.utf8))
            let restartScript = try SNESHakchiTemporaryMenuRestart.script(nonce: nonce, runtimeSHA256: runtimeHash)
            #expect(try Data(contentsOf: directory.appendingPathComponent("restart")) == Data(restartScript.utf8))
            #expect(try Data(contentsOf: directory.appendingPathComponent(request.romName)) == game.rom)
            #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("ready").path))
            var isDirectory: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("profiles/" + game.code).path, isDirectory: &isDirectory) && isDirectory.boolValue)
            let inspection = try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: row.game.code, nonce: nonce,
                stageChallenge: challenge, stageReceipt: request.receipt, expected: expected, challenge: UUID())
            #expect(throws: (any Error).self) {
                try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: row.game.code, nonce: nonce,
                    stageChallenge: UUID(), stageReceipt: request.receipt, expected: expected, challenge: UUID())
            }
            #expect(throws: (any Error).self) {
                try SNESHakchiTemporaryGameHandoff.prepare(menu: menu, code: row.game.code, nonce: nonce,
                    stageChallenge: challenge, stageReceipt: Data("changed".utf8), expected: expected, challenge: UUID())
            }
            let verify = inspection.script.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
                .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).replacingOccurrences(of: "/var/lib", with: data.path)
                .replacingOccurrences(of: "/etc/clover", with: root.path).replacingOccurrences(of: "/proc/mounts", with: mounts.path)
                .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: pin)
                .replacingOccurrences(of: runtimeHash, with: BackupManifest.digest(try Data(contentsOf: runtime.appendingPathComponent("runtime-files.sha256"))))
                .replacingOccurrences(of: loaderSHA, with: BackupManifest.digest(loader))
            let verifyFile = root.appendingPathComponent("verify.sh"); try Data(verify.utf8).write(to: verifyFile)
            func inspect() throws -> (Int32, Data) {
                let process = Process(), output = Pipe(); process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = [verifyFile.path]; process.standardOutput = output; process.standardError = FileHandle.nullDevice
                try process.run(); let bytes = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit(); return (process.terminationStatus, bytes)
            }
            let checked = try inspect(); #expect(checked.0 == 0 && checked.1 == inspection.receipt)
            let unexpected = directory.appendingPathComponent("menu/extra.desktop")
            try Data("unexpected".utf8).write(to: unexpected)
            #expect(try inspect().0 != 0)
            try FileManager.default.removeItem(at: unexpected)
            let unexpectedSave = directory.appendingPathComponent("profile/input/savestate")
            try Data("unexpected".utf8).write(to: unexpectedSave)
            #expect(try inspect().0 != 0)
            try FileManager.default.removeItem(at: unexpectedSave)
            let returnFile = directory.appendingPathComponent("return")
            try Data("tampered".utf8).write(to: returnFile)
            #expect(try inspect().0 != 0)
            try Data(returnScript.utf8).write(to: returnFile)
            let mountFile = directory.appendingPathComponent("mount")
            try Data("tampered".utf8).write(to: mountFile)
            #expect(try inspect().0 != 0)
            try Data(mountScript.utf8).write(to: mountFile)
            let restartFile = directory.appendingPathComponent("restart")
            try Data("tampered".utf8).write(to: restartFile)
            #expect(try inspect().0 != 0)
            try Data(restartScript.utf8).write(to: restartFile)
            try Data("tampered".utf8).write(to: directory.appendingPathComponent("launch"))
            #expect(try inspect().0 != 0)
        } else {
            #expect(p.terminationStatus != 0 && reply.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("ready").path))
            if fault == "existing-folder" { #expect(try Data(contentsOf: directory.appendingPathComponent("foreign")) == sentinel) }
        }
    }
}
