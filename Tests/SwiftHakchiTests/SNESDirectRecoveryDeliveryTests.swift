import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

struct SNESDirectRecoveryDeliveryTests {
    @Test func malformedSelectionCannotBecomeShellCode() throws {
        let malicious = SNESLibraryInventory.Selection(kind: .builtin, id: nil, treeSHA256: nil, selectorSHA256: "'; touch /tmp/should-not-run; #")
        #expect(throws: (any Error).self) {
            try SNESDirectRecoveryDelivery.prepare(helper: SNESDirectRecoveryHelper.bundled(), hwid: String(repeating: "1", count: 32),
                contextSHA256: String(repeating: "a", count: 64), runtimeSHA256: String(repeating: "b", count: 64), selection: malicious, challenge: UUID())
        }
        let inconsistent = SNESLibraryInventory.Selection(kind: .builtin, id: nil, treeSHA256: nil, selectorSHA256: String(repeating: "a", count: 64))
        #expect(throws: (any Error).self) {
            try SNESDirectRecoveryDelivery.prepare(helper: SNESDirectRecoveryHelper.bundled(), hwid: String(repeating: "1", count: 32),
                contextSHA256: String(repeating: "a", count: 64), runtimeSHA256: String(repeating: "b", count: 64), selection: inconsistent, challenge: UUID())
        }
    }
    @Test(arguments: ["new", "same", "different", "link", "truncated", "same-truncated", "open-input", "same-open-input", "race", "race-directory", "nested-noexec"])
    func temporaryDeliveryPreservesExistingFiles(_ scenario: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let runtime = root.appendingPathComponent("runtime"), data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: false)
        _ = try SNESLibraryCopyCommandsTests().makeRuntime(root: root, data: data, runtime: runtime, fault: "valid")
        let busybox = runtime.appendingPathComponent("busybox")
        var shim = try String(contentsOf: busybox, encoding: .utf8)
        shim = shim.replacingOccurrences(of: "case \"$3\" in\n", with: "case \"$3\" in\n      '%d %i') exec /usr/bin/stat -f '%d %i' \"$4\";;\n      %a) exec /usr/bin/stat -f '%Lp' \"$4\";;\n")
        let race = scenario == "race" ? "printf keep > \"$4\"; " : (scenario == "race-directory" ? "/bin/mkdir \"$4\"; " : "")
        shim = shim.replacingOccurrences(of: "  stat)\n", with: "  ln) test \"$2\" = -T || exit 1; \(race)test ! -e \"$4\" && test ! -L \"$4\" || exit 1; exec /bin/ln \"$3\" \"$4\";;\n  stat)\n")
        try Data(shim.utf8).write(to: busybox)
        let helper = try SNESDirectRecoveryHelper.bundled(), nonce = UUID()
        let selection = SNESLibraryInventory.Selection(kind: .builtin, id: nil, treeSHA256: nil, selectorSHA256: BackupManifest.digest(Data()))
        let request = try SNESDirectRecoveryDelivery.prepare(helper: helper, hwid: String(repeating: "1", count: 32),
            contextSHA256: String(repeating: "a", count: 64), runtimeSHA256: String(repeating: "b", count: 64), selection: selection, challenge: nonce)
        if scenario == "new", let path = ProcessInfo.processInfo.environment["HC_DIRECT_DELIVERY_ARM_FIXTURE"] {
            let output = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try Data(request.script.utf8).write(to: output.appendingPathComponent("script"))
            try request.body.write(to: output.appendingPathComponent("input"))
            try request.receipt.write(to: output.appendingPathComponent("receipt"))
        }
        let earlierHelper = runtime.appendingPathComponent("direct-recovery")
        try Data("older helper".utf8).write(to: earlierHelper)
        let target = runtime.appendingPathComponent(SNESDirectRecoveryHelper.consoleFilename), sentinel = data.appendingPathComponent("existing-save")
        try Data("existing save".utf8).write(to: sentinel)
        if scenario == "same" || scenario.hasPrefix("same-") { try helper.write(to: target); try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path) }
        if scenario == "different" { try Data("keep".utf8).write(to: target) }
        if scenario == "link" { try FileManager.default.createSymbolicLink(at: target, withDestinationURL: sentinel) }
        let parts = request.script.components(separatedBy: "# SNES_DIRECT_RECOVERY_DELIVERY_BODY\n")
        #expect(parts.count == 2)
        let stub = """
        set -eu
        set -o pipefail
        B='\(runtime.path)/busybox'; R='\(runtime.path)'; M='\(root.path)'
        regular() { test -f "$1" && test ! -L "$1" && test "$("$B" stat -c '%h' "$1")" = 1; }
        directory() { test -d "$1" && test ! -L "$1"; }
        current_selection() { :; }
        no_game() { :; }
        """ + "\n"
        let script = stub + parts[1].replacingOccurrences(of: "/proc/mounts", with: root.appendingPathComponent("mounts").path)
            .replacingOccurrences(of: "D=\"/proc/$$/fd/8\"", with: "D=\"$R\"")
            .replacingOccurrences(of: "held=\"/proc/$$/fd/7\"", with: "held=\"$stage\"")
            .replacingOccurrences(of: "stat -L -c", with: "stat -c")
        let mounts = "tmpfs /mnt tmpfs rw 0 0\n" + (scenario == "nested-noexec" ? "tmpfs \(runtime.path) tmpfs rw,noexec 0 0\n" : "")
        try Data(mounts.utf8).write(to: root.appendingPathComponent("mounts"))
        let input = root.appendingPathComponent("input"), command = root.appendingPathComponent("delivery.sh")
        let inputBytes = scenario.contains("truncated") ? Data(request.body.prefix(10)) : request.body
        try inputBytes.write(to: input)
        try Data(script.utf8).write(to: command)
        let process = Process(), stdout = Pipe(), stderr = Pipe(), handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        process.executableURL = URL(fileURLWithPath: "/bin/sh"); process.arguments = [command.path]
        let inputPipe = Pipe(), openInput = scenario.contains("open-input")
        if openInput { process.standardInput = inputPipe } else { process.standardInput = handle }
        process.standardOutput = stdout; process.standardError = stderr
        try process.run()
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: deadline); defer { deadline.cancel() }
        if openInput { try inputPipe.fileHandleForWriting.write(contentsOf: inputBytes) }
        defer { if openInput { try? inputPipe.fileHandleForWriting.close() } }
        let reply = stdout.fileHandleForReading.readDataToEndOfFile(), error = stderr.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        #expect(try Data(contentsOf: earlierHelper) == Data("older helper".utf8))
        #expect(try Data(contentsOf: sentinel) == Data("existing save".utf8))
        if ["new", "same", "open-input", "same-open-input"].contains(scenario) {
            #expect(process.terminationStatus == 0, "\(String(decoding: error, as: UTF8.self))")
            #expect(reply == request.receipt)
            #expect(try Data(contentsOf: target) == helper)
        } else {
            #expect(process.terminationStatus != 0)
            if scenario == "different" { #expect(try Data(contentsOf: target) == Data("keep".utf8)) }
            if scenario == "race" { #expect(try Data(contentsOf: target) == Data("keep".utf8)) }
            if scenario == "race-directory" { #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty) }
            if scenario == "link" { #expect(try FileManager.default.destinationOfSymbolicLink(atPath: target.path) == sentinel.path) }
            if scenario.hasPrefix("same-") { #expect(try Data(contentsOf: target) == helper) }
            if scenario == "truncated" { #expect(!FileManager.default.fileExists(atPath: target.path)) }
        }
    }
}
