import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

struct SNESHakchiTemporaryReturnTests {
    @Test(arguments: ["valid", "stop-playing", "start-playing", "lookup-fails", "wrong-profile", "wrong-wrapper", "profile-unmount-fails", "wrapper-unmount-fails", "resume-after-profile", "resume-after-wrapper", "wrapper-fails-once", "return-locked", "partial-profile-only", "persistent-runtime", "foreign-source-device", "foreign-runtime-device"])
    func restoresProfileBeforeStartingNormalMenu(_ fault: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let nonce = UUID(), runtime = root.appendingPathComponent("runtime"), data = root.appendingPathComponent("data")
        let temp = root.appendingPathComponent("tmp"), game = temp.appendingPathComponent("swifthakchi-hakchi-game-" + nonce.uuidString)
        let source = game.appendingPathComponent("profiles"), target = data.appendingPathComponent("clover/profiles/0")
        let initFile = root.appendingPathComponent("init"), mounts = root.appendingPathComponent("mounts"), log = root.appendingPathComponent("log")
        for d in [runtime, source, target] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let lock = runtime.appendingPathComponent("temporary-game-return.lock")
        if fault == "return-locked" { try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false) }
        for path in [initFile, runtime.appendingPathComponent("menu-wrapper"), runtime.appendingPathComponent("temporary-game-return")] { try Data("fixture".utf8).write(to: path) }
        let manifest = Data("fixture manifest".utf8); try manifest.write(to: runtime.appendingPathComponent("runtime-files.sha256"))
        let resumedProfile = ["resume-after-profile", "resume-after-wrapper"].contains(fault)
        let resumedWrapper = ["resume-after-wrapper", "partial-profile-only"].contains(fault)
        if resumedProfile { try Data().write(to: root.appendingPathComponent("profile-unmounted")) }
        if resumedWrapper { try Data().write(to: root.appendingPathComponent("wrapper-unmounted")) }
        let profileMount = resumedProfile ? "" : "tmpfs \(target.path) tmpfs rw 0 0\n"
        let wrapperMount = resumedWrapper ? "" : "tmpfs \(initFile.path) tmpfs rw 0 0\n"
        let runtimeType = fault == "persistent-runtime" ? "ext4" : "tmpfs"
        try Data("tmpfs \(temp.path) tmpfs rw 0 0\ntmpfs \(root.path) \(runtimeType) rw 0 0\n\(profileMount)tmpfs \(initFile.path) tmpfs rw 0 0\n\(wrapperMount)".utf8).write(to: mounts)
        let shim = """
        #!/bin/sh
        op=$1; shift
        case "$op" in
          sha256sum) if test "$1" = -c; then exit 0; fi; exec /usr/bin/shasum -a 256 "$@";;
          pidof) if test '\(fault)' = lookup-fails && test "$1" = retroarch; then exit 2; fi
            if { test '\(fault)' = stop-playing || test '\(fault)' = start-playing; } && test "$1" = retroarch; then echo 432; else exit 1; fi;;
          stat) shift; fmt=$1; path=$2
            case "$fmt" in
              %u) echo 0;; %h) echo 1;;
              '%d') if { test '\(fault)' = foreign-source-device && test "$path" = '\(source.path)'; } || { test '\(fault)' = foreign-runtime-device && test "$path" = '\(runtime.path)'; }; then echo 3; else echo 2; fi;;
              '%d:%i')
                case "$path" in
                  '\(source.path)') echo 1:1;;
                  '\(target.path)') if test '\(fault)' = wrong-profile; then echo 9:9; elif test -f '\(root.path)/profile-unmounted'; then echo 2:2; else echo 1:1; fi;;
                  '\(runtime.path)/temporary-game-return') echo 3:3;;
                  '\(runtime.path)/menu-wrapper') echo 4:4;;
                  '\(initFile.path)') if test '\(fault)' = wrong-wrapper; then echo 9:9; elif test -f '\(root.path)/wrapper-unmounted'; then echo 4:4; else echo 3:3; fi;;
                  *) exit 9;;
                esac;;
              *) exit 9;;
            esac;;
          umount)
            printf 'unmount %s\\n' "$1" >> '\(log.path)'
            if test "$1" = '\(target.path)'; then
              test '\(fault)' != profile-unmount-fails || exit 1
              touch '\(root.path)/profile-unmounted'
              /usr/bin/awk -v p="$1" '$2!=p' '\(mounts.path)' > '\(mounts.path).new'; mv '\(mounts.path).new' '\(mounts.path)'
            else
              test '\(fault)' != wrapper-unmount-fails || exit 1
              if test '\(fault)' = wrapper-fails-once && test ! -f '\(root.path)/failed-once'; then touch '\(root.path)/failed-once'; exit 1; fi
              touch '\(root.path)/wrapper-unmounted'
              /usr/bin/awk -v p="$1" '$2!=p || n++>0' '\(mounts.path)' > '\(mounts.path).new'; mv '\(mounts.path).new' '\(mounts.path)'
            fi;;
          sh) printf 'menu %s\\n' "$2" >> '\(log.path)'; exit 0;;
          *) exec "$op" "$@";;
        esac
        """
        let busybox = runtime.appendingPathComponent("busybox"); try Data(shim.utf8).write(to: busybox)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        let sourceScript = try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: BackupManifest.digest(manifest))
        let script = sourceScript.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
            .replacingOccurrences(of: "M=/mnt", with: "M=" + root.path)
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path)
            .replacingOccurrences(of: "/var/lib", with: data.path)
            .replacingOccurrences(of: "/etc/init.d/S81clover-mcp", with: initFile.path)
            .replacingOccurrences(of: "/proc/mounts", with: mounts.path)
        let file = root.appendingPathComponent("return.sh"); try Data(script.utf8).write(to: file)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = [file.path, fault == "stop-playing" ? "stop" : "start"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        if fault == "wrapper-fails-once" {
            #expect(p.terminationStatus != 0)
            let retry = Process(); retry.executableURL = URL(fileURLWithPath: "/bin/sh"); retry.arguments = [file.path, "start"]
            retry.standardOutput = FileHandle.nullDevice; retry.standardError = FileHandle.nullDevice
            try retry.run(); retry.waitUntilExit()
            #expect(retry.terminationStatus == 0)
        }
        let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        if fault == "valid" {
            #expect(p.terminationStatus == 0)
            #expect(output == "unmount \(target.path)\nunmount \(initFile.path)\nmenu start\n")
            #expect(!FileManager.default.fileExists(atPath: lock.path))
        } else if fault == "stop-playing" {
            #expect(p.terminationStatus == 0)
            #expect(output == "menu stop\n")
        } else if fault == "resume-after-profile" {
            #expect(p.terminationStatus == 0)
            #expect(output == "unmount \(initFile.path)\nmenu start\n")
        } else if fault == "resume-after-wrapper" {
            #expect(p.terminationStatus == 0)
            #expect(output == "menu start\n")
        } else if fault == "wrapper-fails-once" {
            #expect(output == "unmount \(target.path)\nunmount \(initFile.path)\nunmount \(initFile.path)\nmenu start\n")
        } else if fault == "partial-profile-only" {
            #expect(p.terminationStatus == 0)
            #expect(output == "unmount \(target.path)\nmenu start\n")
        } else {
            #expect(p.terminationStatus != 0)
            #expect(!output.contains("menu start"))
            if ["wrong-profile", "wrong-wrapper", "start-playing", "lookup-fails", "return-locked", "persistent-runtime", "foreign-source-device", "foreign-runtime-device"].contains(fault) { #expect(output.isEmpty) }
            if fault == "return-locked" { #expect(FileManager.default.fileExists(atPath: lock.path)) }
        }
    }
}
