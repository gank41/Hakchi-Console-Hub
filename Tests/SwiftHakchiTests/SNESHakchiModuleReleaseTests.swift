import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

struct SNESHakchiModuleReleaseTests {
    @Test func savePublicationKeepsSourceWhenDestinationBecomesDirectory() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("pending.srm"), dest = root.appendingPathComponent("cartridge.sram")
        try Data("new progress".utf8).write(to: source)
        try Data("old progress".utf8).write(to: dest)
        let busybox = root.appendingPathComponent("busybox")
        let shim = #"""
        #!/bin/sh
        command=$1; shift
        case "$command" in
          dd) exec /bin/dd "$1" "$2";;
          cmp) exec /usr/bin/cmp "$@";;
          stat) shift 2; exec /usr/bin/stat -f '%d:%i' "$1";;
          mv) shift; /bin/rm "$2"; /bin/mkdir "$2"; exec /bin/mv "$@";;
          sync) exit 0;;
          *) exec "$command" "$@";;
        esac
        """# + "\n"
        try Data(shim.utf8).write(to: busybox)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        let original = Data("#!/bin/sh\nsram=$1; rsram=$2\n[ ! -z \"$sram\" ] && [ -f \"$rsram\" ] && mv -f \"$rsram\" \"$sram\"\n".utf8)
        let script = try SNESHakchiModuleRelease.protectSRAMPublication(original, verifyDestination: true)
        if let fixture = ProcessInfo.processInfo.environment["HC_SRAM_PUBLISH_ARM_FIXTURE"] {
            try Data(SNESHakchiModuleRelease.verifiedSRAMPublisherCandidate.utf8).write(to: URL(fileURLWithPath: fixture))
        }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", try #require(String(data: script, encoding: .utf8)).replacingOccurrences(of: "/mnt/swifthakchi/busybox", with: busybox.path), "sh", dest.path, source.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus != 0)
        #expect(try Data(contentsOf: source) == Data("new progress".utf8))
    }
    @Test(arguments: ["copy-fails", "silent-short-copy", "no-save", "success", "directory", "dangling-link", "linked-save"])
    func existingSaveCopyFailureStopsBeforeGameplay(_ scenario: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("saved.sram"), stage = root.appendingPathComponent("current.srm")
        let commands = root.appendingPathComponent("commands"), marker = root.appendingPathComponent("game-started")
        try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: false)
        if scenario == "directory" { try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false) }
        else if scenario == "dangling-link" { try FileManager.default.createSymbolicLink(at: source, withDestinationURL: root.appendingPathComponent("missing")) }
        else if scenario == "linked-save" {
            let target = root.appendingPathComponent("linked-target")
            try Data("existing progress".utf8).write(to: target)
            try FileManager.default.createSymbolicLink(at: source, withDestinationURL: target)
        } else if scenario != "no-save" { try Data("existing progress".utf8).write(to: source) }
        let cp = commands.appendingPathComponent("cp")
        let cpScript = scenario == "copy-fails" ? "#!/bin/sh\nexit 1\n" : scenario == "silent-short-copy" ? "#!/bin/sh\nprintf partial > \"$3\"\n" : "#!/bin/sh\nexec /bin/cp \"$@\"\n"
        try Data(cpScript.utf8).write(to: cp)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cp.path)
        let busybox = commands.appendingPathComponent("busybox")
        try Data("#!/bin/sh\nshift\nexec /usr/bin/cmp \"$@\"\n".utf8).write(to: busybox)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        let original = #"""
        #!/bin/sh
        sram=$1; rsram=$2; rsav=$2; marker=$3
        if [ "$4" = fds ]; then
          [ ! -z "$sram" ] && [ -f "$sram" ] && cp -f "$sram" "$rsav"
        else
          [ ! -z "$sram" ] && [ -f "$sram" ] && cp -f "$sram" "$rsram"
        fi
        : > "$marker"
        """# + "\n"
        let transformed = try SNESHakchiModuleRelease.protectSRAMLoad(Data(original.utf8))
        for kind in ["snes", "fds"] {
            try? FileManager.default.removeItem(at: marker)
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", try #require(String(data: transformed, encoding: .utf8)).replacingOccurrences(of: "/mnt/swifthakchi/busybox", with: busybox.path), "sh", source.path, stage.path, marker.path, kind]
            var env = ProcessInfo.processInfo.environment; env["PATH"] = commands.path + ":/usr/bin:/bin"; p.environment = env
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            let shouldRun = scenario == "success" || scenario == "no-save"
            #expect((p.terminationStatus == 0) == shouldRun)
            #expect(FileManager.default.fileExists(atPath: marker.path) == shouldRun)
            if ["copy-fails", "silent-short-copy", "success", "linked-save"].contains(scenario) { #expect(try Data(contentsOf: source) == Data("existing progress".utf8)) }
            if scenario == "success" { #expect(try Data(contentsOf: stage) == Data("existing progress".utf8)) }
        }
    }
    @Test(arguments: ["none", "state", "state-gz", "sram", "sav", "dangling-link"])
    func pendingTemporarySaveIsPreservedBeforeANewSession(_ scenario: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("started")
        let name = ["state": "a", "state-gz": "a.gz", "sram": "r", "sav": "s", "dangling-link": "r"][scenario]
        if let name {
            let pending = root.appendingPathComponent(name)
            if scenario == "dangling-link" { try FileManager.default.createSymbolicLink(at: pending, withDestinationURL: root.appendingPathComponent("missing")) }
            else { try Data("recoverable progress".utf8).write(to: pending) }
        }
        let wildcard = "rm -f /var/cache/*.state /var/cache/*.auto /var/cache/*.srm /var/cache/*.sav"
        let original = Data(("#!/bin/sh\nautosave=$1/a; rsram=$1/r; rsav=$1/s\n" + wildcard + "\n: > \"$2\"\nsleep 6\n" + wildcard + "\n").utf8)
        let edited = try SNESHakchiModuleRelease.restrictSaveCleanup(original, expectedSHA256: BackupManifest.digest(original))
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Stop after the marker, avoiding the upstream six-second delay.
        let script = try #require(String(data: edited, encoding: .utf8)).replacingOccurrences(of: "sleep 6", with: ":")
        p.arguments = ["-c", script, "sh", root.path, marker.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        #expect((p.terminationStatus == 0) == (scenario == "none"))
        #expect(FileManager.default.fileExists(atPath: marker.path) == (scenario == "none"))
        if let name, scenario != "dangling-link" { #expect(try Data(contentsOf: root.appendingPathComponent(name)) == Data("recoverable progress".utf8)) }
        if scenario == "dangling-link" { #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("r").path).hasSuffix("/missing")) }
    }
    @Test(arguments: ["success", "copy", "partial", "compare"])
    func sramPublicationKeepsExistingSaveWhenCopyFails(_ fault: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("new.srm"), dest = root.appendingPathComponent("cartridge.sram")
        try Data("new save".utf8).write(to: source)
        try Data("old save".utf8).write(to: dest)
        let commands = root.appendingPathComponent("commands")
        try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: false)
        let busybox = commands.appendingPathComponent("busybox")
        let dd = fault == "copy" ? "exit 1" : (fault == "partial" ? "target=${2#of=}; printf partial > \"$target\"; exit 1" : "exec /bin/dd \"$1\" \"$2\"")
        let compare = fault == "compare" ? "exit 1" : "exec /usr/bin/cmp \"$@\""
        let body = "#!/bin/sh\ncommand=$1; shift\ncase \"$command\" in dd) " + dd + ";; cmp) " + compare + ";; stat) shift 2; exec /usr/bin/stat -f '%d:%i' \"$1\";; *) exec \"$command\" \"$@\";; esac\n"
        try Data(body.utf8).write(to: busybox)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        let publisher = SNESHakchiModuleRelease.sramPublisher.replacingOccurrences(of: "/mnt/swifthakchi/busybox", with: busybox.path)
        // Match the real launcher's conditional call: shell errexit is disabled
        // inside a function invoked on the left of ||.
        p.arguments = ["-c", publisher + "\nhc_publish_sram \"$1\" \"$2\" || exit 1", "sh", source.path, dest.path]
        var env = ProcessInfo.processInfo.environment; env["PATH"] = commands.path + ":/usr/bin:/bin:/usr/sbin:/sbin"; p.environment = env
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        #expect((p.terminationStatus == 0) == (fault == "success"))
        #expect(try Data(contentsOf: dest) == Data((fault == "success" ? "new save" : "old save").utf8))
        if fault != "success" { #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".cartridge.sram.hakchi-") }) }
    }
    @Test(arguments: ["success", "sync-fails", "remove-fails", "same-path", "alias-path"])
    func completedSaveRemovesCacheOnlyAfterDurablePublication(_ scenario: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("new.srm")
        let destinationPath = scenario == "same-path" ? source.path : scenario == "alias-path" ? root.path + "/./new.srm" : root.appendingPathComponent("cartridge.sram").path
        let commands = root.appendingPathComponent("commands")
        try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: false)
        try Data("new progress".utf8).write(to: source)
        if scenario != "same-path" && scenario != "alias-path" { try Data("old progress".utf8).write(to: URL(fileURLWithPath: destinationPath)) }
        let busybox = commands.appendingPathComponent("busybox"), rm = commands.appendingPathComponent("rm")
        let sync = scenario == "sync-fails" ? "exit 1" : "exit 0"
        let body = "#!/bin/sh\ncommand=$1; shift\ncase \"$command\" in dd) exec /bin/dd \"$1\" \"$2\";; cmp) exec /usr/bin/cmp \"$@\";; stat) shift 2; exec /usr/bin/stat -f '%d:%i' \"$1\";; sync) " + sync + ";; *) exec \"$command\" \"$@\";; esac\n"
        try Data(body.utf8).write(to: busybox)
        try Data((scenario == "remove-fails" ? "#!/bin/sh\nexit 1\n" : "#!/bin/sh\nexec /bin/rm \"$@\"\n").utf8).write(to: rm)
        for file in [busybox, rm] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path) }
        let original = Data("#!/bin/sh\nsram=$1; rsram=$2\n[ ! -z \"$sram\" ] && [ -f \"$rsram\" ] && mv -f \"$rsram\" \"$sram\"\n".utf8)
        let transformed = try SNESHakchiModuleRelease.protectSRAMPublication(original)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", try #require(String(data: transformed, encoding: .utf8)).replacingOccurrences(of: "/mnt/swifthakchi/busybox", with: busybox.path), "sh", destinationPath, source.path]
        var env = ProcessInfo.processInfo.environment; env["PATH"] = commands.path + ":/usr/bin:/bin"; p.environment = env
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        #expect((p.terminationStatus == 0) == (scenario == "success"))
        #expect(FileManager.default.fileExists(atPath: source.path) == (scenario != "success"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: destinationPath)) == Data("new progress".utf8))
    }
    private let fixture = Data(base64Encoded: "UEsDBBQAAAAIALVra11msHyvEgAAABAAAAAOAAAAcmV0cm9hcmNoLmhtb2RLK8rPK0nNS1FIy6woKS1KBQBQSwMEFAAAAAgAtWtrXeF2gmIOAAAADAAAABUAAABjb3Jlcy9zbmVzOXgyMDEwLmhtb2RLzi9KVUjLrCgpLUoFAFBLAQIUAxQAAAAIALVra11msHyvEgAAABAAAAAOAAAAAAAAAAAAAACAAQAAAAByZXRyb2FyY2guaG1vZFBLAQIUAxQAAAAIALVra13hdoJiDgAAAAwAAAAVAAAAAAAAAAAAAACAAT4AAABjb3Jlcy9zbmVzOXgyMDEwLmhtb2RQSwUGAAAAAAIAAgB/AAAAfwAAAAAA")!
    private let pins = SNESHakchiModuleRelease.Pins(archiveBytes: 276,
        archiveSHA256: "a2287c86427e7c7c9f1e3276cc3dfd694c838ece7f7b9fd4cf12e41f51177ca7",
        frontendBytes: 16, frontendSHA256: "d8d0be37a521cc25207bd5a6c762b7fedf30fe3eb61d8448b5a5bd05bed90839",
        coreBytes: 12, coreSHA256: "7b75d94b3aace5dd3b734ee2c72d6d28924feb08929a15a2b3e069e3a9af9c01")

    @Test func extractsOnlyTheTwoPinnedModules() throws {
        let modules = try SNESHakchiModuleRelease.extract(fixture, pins: pins)
        #expect(modules.frontend == Data("frontend fixture".utf8))
        #expect(modules.core == Data("core fixture".utf8))
    }
    @Test func changedArchiveOrWrongModulePinIsRejected() {
        var bad = fixture; bad[10] ^= 1
        #expect(throws: (any Error).self) { try SNESHakchiModuleRelease.extract(bad, pins: pins) }
        var wrong = pins; wrong.coreSHA256 = String(repeating: "0", count: 64)
        #expect(throws: (any Error).self) { try SNESHakchiModuleRelease.extract(fixture, pins: wrong) }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil))
    func officialPublishedArchiveMatchesPinnedModules() throws {
        let path = try #require(ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"])
        let modules = try SNESHakchiModuleRelease.fromLocalArchive(URL(fileURLWithPath: path))
        #expect(modules.frontend.count == 1_606_173 && modules.core.count == 620_001)
        let child = try SNESHakchiModuleRelease.childWithScopedSaveCleanup(from: modules)
        let script = try #require(String(data: child, encoding: .utf8))
        #expect(!script.contains("rm -f /var/cache/*.state"))
        #expect(script.contains("for pending in \"$autosave\" \"$autosave.gz\" \"$rsram\" \"$rsav\""))
        #expect(script.contains("sleep 6\n: # Preserve current-session saves"))
        #expect(script.contains("hc_publish_sram \"$rsram\" \"$sram\" || exit 1"))
        #expect(!script.contains("mv -f \"$rsram\" \"$sram\""))
        #expect(script.contains("/mnt/swifthakchi/busybox cmp -s \"$sram\" \"$rsram\" || exit 1"))
        #expect(!script.contains("&& cp -f \"$sram\" \"$rsram\""))
    }
    @Test func localArchiveRejectsWrongDataAndSymbolicLinks() throws {
        let directory = try testDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
        let archive = directory.appendingPathComponent("archive.zip"), link = directory.appendingPathComponent("linked.zip")
        try Data("not the official archive".utf8).write(to: archive)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: archive)
        #expect(throws: (any Error).self) { try SNESHakchiModuleRelease.fromLocalArchive(archive) }
        #expect(throws: (any Error).self) { try SNESHakchiModuleRelease.fromLocalArchive(link) }
    }
    @Test func childSaveCleanupIsScopedAndDoesNotDeleteActiveSessionSaves() throws {
        let wildcard = "rm -f /var/cache/*.state /var/cache/*.auto /var/cache/*.srm /var/cache/*.sav"
        let original = Data(("# saves if any\n" + wildcard + "\n# running\nsleep 6\n" + wildcard + "\n").utf8)
        let edited = try SNESHakchiModuleRelease.restrictSaveCleanup(original, expectedSHA256: BackupManifest.digest(original))
        let script = try #require(String(data: edited, encoding: .utf8))
        #expect(!script.contains("/var/cache/*."))
        #expect(script.contains("for pending in \"$autosave\" \"$autosave.gz\" \"$rsram\" \"$rsav\""))
        #expect(script.contains("sleep 6\n: # Preserve current-session saves"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["game.state.auto", "game.state.auto.gz", "game.srm", "game.sav", "another-game.srm"] {
            try Data("saved".utf8).write(to: directory.appendingPathComponent(name))
        }
        let runningCleanup = try #require(script.components(separatedBy: "\n").first { $0.hasPrefix(": # Preserve current-session saves") })
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Use positional expansion by the shell, not shell interpolation of the test path.
        process.arguments = ["-c", "autosave=\"$1/game.state.auto\"; rsram=\"$1/game.srm\"; rsav=\"$1/game.sav\"; printf 'new save' > \"$rsram\"\n" + runningCleanup, "sh", directory.path]
        try process.run(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("another-game.srm").path))
        #expect(try Data(contentsOf: directory.appendingPathComponent("game.srm")) == Data("new save".utf8))
        #expect(try Data(contentsOf: directory.appendingPathComponent("game.sav")) == Data("saved".utf8))
        #expect(throws: (any Error).self) { try SNESHakchiModuleRelease.restrictSaveCleanup(original + Data("changed".utf8), expectedSHA256: BackupManifest.digest(original)) }
        #expect(throws: (any Error).self) { try SNESHakchiModuleRelease.restrictSaveCleanup(Data("unexpected".utf8), expectedSHA256: BackupManifest.digest(Data("unexpected".utf8))) }
        #expect(throws: (any Error).self) { try SNESHakchiModuleRelease.protectSRAMPublication(Data("unexpected".utf8)) }
    }
}
