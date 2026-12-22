import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

struct SNESHakchiTemporaryDirectLauncherTests {
    @Test func descriptorTrialBindsItsOwnROMSaveWithoutChangingTheTestedOwner() throws {
        let rom = String(repeating: "a", count: 64)
        let original = try SNESHakchiTemporaryDirectLauncher.ownerScripts(ownerSHA256: SNESRAMMenuSignalTrialBuilder.ownerSHA256, romSHA256: rom)
        #expect(original.reentry == SNESHakchiTemporaryDirectLauncher.temporaryReentry)
        #expect(original.start == SNESHakchiTemporaryDirectLauncher.startOwner)
        let trial = try SNESHakchiTemporaryDirectLauncher.ownerScripts(ownerSHA256: SNESHakchiTemporaryDirectLaunch.descriptorTrialOwnerSHA256, romSHA256: rom)
        #expect(trial.reentry.contains("$profile/200.srm"))
        #expect(!trial.reentry.contains("$profile/alien3.srm"))
        #expect(trial.start.contains("HC_TRIAL_ROM_SHA256=" + rom))
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectLauncher.ownerScripts(ownerSHA256: SNESHakchiTemporaryDirectLaunch.descriptorTrialOwnerSHA256, romSHA256: "bad;command") }
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectLauncher.ownerScripts(ownerSHA256: String(repeating: "0", count: 64), romSHA256: rom) }
    }
    @Test(arguments: ["match", "other", "missing", "duplicate", "frame", "flag-as-value"])
    func stagedDisplayModeMustMatchTheManagersRequest(_ scenario: String) throws {
        let code = "CLV-U-123AB"
        var args = ["--title-code", code]
        switch scenario {
        case "match": args += ["--video-mode", "crt-filter"]
        case "other": args += ["--video-mode", "pixel-perfect"]
        case "duplicate": args += ["--video-mode", "crt-filter", "--video-mode", "crt-filter"]
        case "frame": args += ["--video-mode", "crt-filter", "--decorative-frame-path", "/usr/share/backgrounds/frame"]
        case "flag-as-value": args += ["--video-mode", "--title-code", code]
        default: break
        }
        let script = "set -eu\n" + (try SNESHakchiTemporaryDirectLauncher.managerSaveArguments(gameCode: code)) +
            (try SNESHakchiTemporaryDirectLauncher.checkedDisplayArgument("crt-filter")) + "printf ready"
        let p = Process(), output = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh"] + args; p.standardOutput = output; p.standardError = FileHandle.nullDevice
        try p.run(); let bytes = output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        #expect((p.terminationStatus == 0) == (scenario == "match"))
        #expect(String(decoding: bytes, as: UTF8.self) == (scenario == "match" ? "ready" : ""))
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectLauncher.checkedDisplayArgument("bad-mode") }
    }
    @Test(arguments: ["none", "title", "matching", "full", "irrelevant-empty", "wrong-title", "wrong-save", "without-title", "duplicate", "missing", "empty", "flag-as-value", "stray", "unknown", "duplicate-other"])
    func managerSavePathMatchesTheTemporaryGame(_ scenario: String) throws {
        let code = "CLV-U-123AB", save = "/var/lib/clover/profiles/0/CLV-U-123AB/cartridge.sram"
        var args: [String]
        switch scenario {
        case "none": args = []
        case "title": args = ["--title-code", code]
        case "matching": args = ["--title-code", code, "--save-data-backing-file", save]
        case "full": args = ["--title-code", code, "--video-mode", "pixel-perfect", "--start-transition-fd", "15", "--finish-transition-fd", "16", "--save-data-backing-file", save, "--rollback-mode", "record", "--rollback-output-dir", "/var/cache/clover/volatile/CLV-U-123AB/suspendpoint0/rollback/", "--save-screenshot-on-quit", "/var/cache/clover/volatile/CLV-U-123AB/suspendpoint0/state.png", "--save-time-path", "/var/cache/clover/volatile/CLV-U-123AB/suspendpoint0/state.time"]
        case "irrelevant-empty": args = ["--video-mode", ""]
        case "wrong-title": args = ["--title-code", "CLV-U-00000"]
        case "wrong-save": args = ["--title-code", code, "--save-data-backing-file", "/var/lib/clover/profiles/0/CLV-U-00000/cartridge.sram"]
        case "without-title": args = ["--save-data-backing-file", save]
        case "duplicate": args = ["--title-code", code, "--title-code", code]
        case "missing": args = ["--title-code"]
        case "flag-as-value": args = ["--title-code", code, "--decorative-frame-path", "--save-data-backing-file", save]
        case "stray": args = ["--title-code", code, "unexpected"]
        case "unknown": args = ["--unknown-option", "value"]
        case "duplicate-other": args = ["--video-mode", "pixel-perfect", "--video-mode", "pixel-perfect"]
        default: args = ["--title-code", ""]
        }
        args += ["--wait-transition-fd", "14"]
        // Keep the missing-value case at the end of the argument list.
        if scenario == "missing" { args = ["--title-code"] }
        let p = Process(), output = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "set -eu\n" + (try SNESHakchiTemporaryDirectLauncher.managerSaveArguments(gameCode: code)) + "printf '%s' \"$manager_save_bound\"", "sh"] + args
        p.standardOutput = output; p.standardError = FileHandle.nullDevice
        try p.run(); let result = output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        #expect((p.terminationStatus == 0) == ["none", "title", "matching", "full", "irrelevant-empty"].contains(scenario))
        if p.terminationStatus == 0 {
            #expect(String(decoding: result, as: UTF8.self) == (["matching", "full"].contains(scenario) ? "1" : "0"))
        }
        #expect(throws: (any Error).self) { try SNESHakchiTemporaryDirectLauncher.managerSaveArguments(gameCode: "CLV-U-BAD;X") }
    }
    @Test(arguments: ["first", "second", "race-second", "active", "incomplete", "symlink", "missing-save", "empty-save", "large-save", "hardlink-save", "bad-pid", "bad-events", "broken-pidof", "empty-pidof", "third", "interrupted"], [false, true])
    func temporaryReentryPreservesSaveAndCompletedSession(_ scenario: String, _ descriptorTrial: Bool) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let runtime = root.appendingPathComponent("run"), profile = root.appendingPathComponent("profile")
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false)
        let busybox = root.appendingPathComponent("busybox")
        let shim = #"""
        #!/bin/sh
        case "$1" in
          pidof) if test "$2" = clover-mcp; then printf '101\n'; exit 0; fi; test "$HC_TEST_BROKEN" != 1 || exit 127; test "$HC_TEST_EMPTY" != 1 || exit 0; test "$HC_TEST_ACTIVE" != 1 || { printf '123\n'; exit 0; }; exit 1;;
          stat) shift; test "$1" = -c; fmt=$2; path=$3
            case "$fmt" in
              '%u %h %a %s') /usr/bin/stat -f '0 %l %Lp %z' "$path";;
              '%u %a') /usr/bin/stat -f '0 %Lp' "$path";;
              '%s') /usr/bin/stat -f '%z' "$path";;
              *) exit 90;;
            esac;;
          *) cmd=$1; shift; exec "$cmd" "$@";;
        esac
        """# + "\n"
        try Data(shim.utf8).write(to: busybox)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        let lifecycle = runtime.appendingPathComponent("trial-owner-lifecycle"), pid = runtime.appendingPathComponent("trial-emulator.pid")
        let complete = "OWNER_START\nPOWER_READY\nWAIT_BEGIN\nWAIT_DONE\nGAME_STARTED\nSIGNAL_RECEIVED\nTRANSITION_BEGIN\nGAME_REAPED\nTRANSITION_FINISH\nOWNER_RETURN\n"
        let digest = String(repeating: "a", count: 64)
        let save = profile.appendingPathComponent(descriptorTrial ? "200.srm" : "alien3.srm")
        if scenario != "first" {
            try FileManager.default.createDirectory(at: runtime.appendingPathComponent("trial-launch-1.claim"), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let events = scenario == "incomplete" ? "OWNER_START\n" : (scenario == "bad-events" ? complete + "\n" : complete)
            try Data(events.utf8).write(to: lifecycle)
            try Data((scenario == "bad-pid" ? "0\n" : "321\n").utf8).write(to: pid)
            if scenario == "symlink" { try FileManager.default.createSymbolicLink(at: save, withDestinationURL: root.appendingPathComponent("missing")) }
            else if scenario != "missing-save" {
                let count = scenario == "empty-save" ? 0 : (scenario == "large-save" ? 131073 : 8192)
                try Data(repeating: 0x5a, count: count).write(to: save)
                if scenario == "hardlink-save" { try FileManager.default.linkItem(at: save, to: root.appendingPathComponent("linked-save")) }
            }
            if scenario == "third" { try Data("prior".utf8).write(to: runtime.appendingPathComponent("trial-owner-lifecycle.first")) }
            if scenario == "interrupted" { try FileManager.default.createDirectory(at: runtime.appendingPathComponent("trial-launch-2.claim"), withIntermediateDirectories: false) }
        }
        let ownerDigest = descriptorTrial ? SNESHakchiTemporaryDirectLaunch.descriptorTrialOwnerSHA256 : SNESRAMMenuSignalTrialBuilder.ownerSHA256
        let reentry = try SNESHakchiTemporaryDirectLauncher.ownerScripts(ownerSHA256: ownerDigest, romSHA256: digest).reentry
        let p = Process(), output = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "set -eu\nB=$1; O=$2; profile=$3\n" + reentry + "printf 'ready\\n'", "sh", busybox.path, runtime.path, profile.path]
        var env = ProcessInfo.processInfo.environment; env["HC_TEST_ACTIVE"] = scenario == "active" ? "1" : "0"; env["HC_TEST_BROKEN"] = scenario == "broken-pidof" ? "1" : "0"; env["HC_TEST_EMPTY"] = scenario == "empty-pidof" ? "1" : "0"; p.environment = env
        p.standardOutput = output; p.standardError = FileHandle.nullDevice
        let rival = Process(); rival.executableURL = p.executableURL; rival.arguments = p.arguments; rival.environment = env
        rival.standardOutput = FileHandle.nullDevice; rival.standardError = FileHandle.nullDevice
        try p.run()
        if scenario == "race-second" { try rival.run() }
        let result = output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        if scenario == "race-second" {
            rival.waitUntilExit()
            #expect([p.terminationStatus, rival.terminationStatus].filter { $0 == 0 }.count == 1)
            #expect(try Data(contentsOf: save) == Data(repeating: 0x5a, count: 8192))
        } else {
            #expect((p.terminationStatus == 0) == ["first", "second"].contains(scenario))
        }
        if scenario == "first" {
            let next = Process(); next.executableURL = URL(fileURLWithPath: "/bin/sh"); next.arguments = p.arguments
            next.environment = env; next.standardOutput = FileHandle.nullDevice; next.standardError = FileHandle.nullDevice
            try next.run(); next.waitUntilExit(); #expect(next.terminationStatus != 0)
        }
        if scenario == "second" {
            #expect(String(decoding: result, as: UTF8.self) == "ready\n")
            #expect(try Data(contentsOf: runtime.appendingPathComponent("trial-owner-lifecycle.first")) == Data(complete.utf8))
            #expect(try Data(contentsOf: runtime.appendingPathComponent("trial-emulator.pid.first")) == Data("321\n".utf8))
            #expect(try Data(contentsOf: save) == Data(repeating: 0x5a, count: 8192))
        }
        if !["first", "second", "race-second"].contains(scenario) {
            #expect(FileManager.default.fileExists(atPath: lifecycle.path))
            #expect(FileManager.default.fileExists(atPath: pid.path))
        }
    }
    @Test func simultaneousFirstLaunchHasOneOwner() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let runtime = root.appendingPathComponent("run"), profile = root.appendingPathComponent("profile")
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false)
        let busybox = root.appendingPathComponent("busybox")
        let shim = #"""
        #!/bin/sh
        case "$1" in
          pidof) if test "$2" = clover-mcp; then printf '101\n'; exit 0; fi; exit 1;;
          *) command=$1; shift; exec "$command" "$@";;
        esac
        """# + "\n"
        try Data(shim.utf8).write(to: busybox)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        let script = "set -eu\nB=$1; O=$2; profile=$3\n" + SNESHakchiTemporaryDirectLauncher.temporaryReentry
        let processes = (0..<2).map { _ in
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script, "sh", busybox.path, runtime.path, profile.path]
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            return process
        }
        try processes.forEach { try $0.run() }
        processes.forEach { $0.waitUntilExit() }
        #expect(processes.filter { $0.terminationStatus == 0 }.count == 1)
    }
    @Test func handsManagerDescriptorsAndCleanEnvironmentToOwner() throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let busybox = root.appendingPathComponent("busybox"), owner = root.appendingPathComponent("owner")
        let shim = "#!/bin/sh\ncase \"$1\" in readlink) printf '%s\\n' 'anon_inode:[eventfd]';; env) shift; exec /usr/bin/env \"$@\";; *) exit 1;; esac\n"
        let program = "#!/bin/sh\nprintf '%s|%s|%s|%s|%s|%s|%s\\n' \"$1\" \"$2\" \"$3\" \"$HOME\" \"$XDG_CONFIG_HOME\" \"$XDG_CACHE_HOME\" \"${UNTRUSTED-unset}\"\n"
        for (file, text) in [(busybox, shim), (owner, program)] {
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let process = Process(), output = Pipe(); process.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = "set -eu\nB=$1; owner=$2; home=$3; profile=$4; shift 4\n" +
            SNESHakchiTemporaryDirectLauncher.transitionArguments + SNESHakchiTemporaryDirectLauncher.startOwner
        process.arguments = ["-c", script, "sh", busybox.path, owner.path, "/verified/home", "/trial/profile", "--wait-transition-fd", "14", "--start-transition-fd", "15", "--finish-transition-fd", "16"]
        var env = ProcessInfo.processInfo.environment; env["UNTRUSTED"] = "leaked"; process.environment = env
        process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try process.run(); let bytes = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(String(decoding: bytes, as: UTF8.self) == "14|15|16|/verified/home|/verified/home/.config|/trial/profile|unset\n")
    }
    @Test(arguments: ["valid", "missing", "duplicate", "same", "bad-number", "wrong-type", "dangling", "too-many"])
    func acceptsThreeDistinctDescriptorNumbersOfEventFDType(_ scenario: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let busybox = root.appendingPathComponent("busybox")
        let stub = "#!/bin/sh\ncase \"$1:$2\" in readlink:*/fd/17) printf '%s\\n' regular;; readlink:*/fd/*) printf '%s\\n' 'anon_inode:[eventfd]';; *) exit 1;; esac\n"
        try Data(stub.utf8).write(to: busybox)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        var args = ["--title-code", "CLV-U-ABCDE", "--wait-transition-fd", "14", "--start-transition-fd", "15", "--finish-transition-fd", "16"]
        switch scenario {
        case "missing": args.removeLast(2)
        case "duplicate": args += ["--wait-transition-fd", "19"]
        case "same": args[7] = "14"
        case "bad-number": args[3] = "014"
        case "wrong-type": args[3] = "17"
        case "dangling": args += ["--wait-transition-fd"]
        case "too-many": args += Array(repeating: "--unused", count: 57)
        default: break
        }
        for options in ["set -u", "set -eu"] {
            let p = Process(), output = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
            let script = options + "\nB=$1; shift\n" + SNESHakchiTemporaryDirectLauncher.transitionArguments + "\nprintf '%s %s %s\\n' \"$waitfd\" \"$startfd\" \"$finishfd\"\n"
            p.arguments = ["-c", script, "sh", busybox.path] + args
            p.standardOutput = output; p.standardError = FileHandle.nullDevice
            try p.run(); let result = output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            #expect((p.terminationStatus == 0) == (scenario == "valid"))
            #expect(String(decoding: result, as: UTF8.self) == (scenario == "valid" ? "14 15 16\n" : ""))
        }
    }
}
