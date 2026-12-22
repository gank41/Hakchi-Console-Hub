import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

struct SNESHakchiTemporaryMountTests {
    @Test(arguments: ["valid", "profile-fails", "wrapper-fails", "identity-stat-fails", "cleanup-stat-fails", "cleanup-hash-fails", "game-running", "lookup-fails", "manager-running", "already-profile", "already-wrapper", "persistent-runtime", "foreign-source-device", "foreign-runtime-device", "existing-return"])
    func protectsExistingProfilesDuringPartialMountFailure(_ fault: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let nonce = UUID(), runtime = root.appendingPathComponent("runtime"), data = root.appendingPathComponent("data")
        let temp = root.appendingPathComponent("tmp"), game = temp.appendingPathComponent("swifthakchi-hakchi-game-" + nonce.uuidString)
        let source = game.appendingPathComponent("profiles"), target = data.appendingPathComponent("clover/profiles/0")
        let initFile = root.appendingPathComponent("init"), mounts = root.appendingPathComponent("mounts"), log = root.appendingPathComponent("log")
        for d in [runtime, source, target] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let sentinel = target.appendingPathComponent("existing-save")
        try Data("existing save".utf8).write(to: sentinel)
        for file in [initFile, runtime.appendingPathComponent("menu-wrapper")] { try Data("fixture".utf8).write(to: file) }
        let manifest = Data("fixture manifest".utf8); try manifest.write(to: runtime.appendingPathComponent("runtime-files.sha256"))
        let runtimeHash = BackupManifest.digest(manifest)
        let returnScript = try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: runtimeHash)
        try Data(returnScript.utf8).write(to: game.appendingPathComponent("return"))
        let copiedReturn = runtime.appendingPathComponent("temporary-game-return")
        if fault == "already-wrapper" { try Data(returnScript.utf8).write(to: copiedReturn) }
        if fault == "existing-return" { try Data("keep existing".utf8).write(to: copiedReturn) }
        if fault == "already-profile" { try Data().write(to: root.appendingPathComponent("profile-mounted")) }
        if fault == "already-wrapper" { try Data().write(to: root.appendingPathComponent("wrapper-mounted")) }
        let existingProfile = fault == "already-profile" ? "tmpfs \(target.path) tmpfs rw 0 0\n" : ""
        let existingWrapper = fault == "already-wrapper" ? "tmpfs \(initFile.path) tmpfs rw 0 0\n" : ""
        let runtimeType = fault == "persistent-runtime" ? "ext4" : "tmpfs"
        try Data("tmpfs \(temp.path) tmpfs rw 0 0\ntmpfs \(root.path) \(runtimeType) rw 0 0\n\(existingProfile)tmpfs \(initFile.path) tmpfs rw 0 0\n\(existingWrapper)".utf8).write(to: mounts)
        let shim = """
        #!/bin/sh
        op=$1; shift
        case "$op" in
          sha256sum) if test "$1" = -c; then exit 0; fi; if test '\(fault)' = cleanup-hash-fails && test -f '\(root.path)/hash-fails' && test "$1" = '\(runtime.path)/temporary-game-return'; then exit 2; fi; exec /usr/bin/shasum -a 256 "$@";;
          pidof) if test '\(fault)' = lookup-fails && test "$1" = retroarch; then exit 2; fi
            if { test '\(fault)' = manager-running && test "$1" = clover-mcp; } || { test '\(fault)' = game-running && test "$1" = retroarch; }; then echo 432; else exit 1; fi;;
          stat) shift; fmt=$1; path=$2
            case "$fmt" in
              %u) echo 0;; %h) echo 1;; %d) if { test '\(fault)' = foreign-source-device && test "$path" = '\(source.path)'; } || { test '\(fault)' = foreign-runtime-device && test "$path" = '\(runtime.path)'; }; then echo 3; else echo 2; fi;;
              '%d:%i')
                if test '\(fault)' = identity-stat-fails && { test "$path" = '\(initFile.path)' || test "$path" = '\(runtime.path)/menu-wrapper'; }; then exit 2; fi
                if test '\(fault)' = cleanup-stat-fails && test -f '\(root.path)/profile-mounted' && { test "$path" = '\(target.path)' || test "$path" = '\(source.path)'; }; then exit 2; fi
                case "$path" in
                  '\(source.path)') echo 1:1;;
                  '\(target.path)') if test -f '\(root.path)/profile-mounted'; then echo 1:1; else echo 2:2; fi;;
                  '\(runtime.path)/temporary-game-return') echo 3:3;;
                  '\(runtime.path)/menu-wrapper') echo 4:4;;
                  '\(initFile.path)') if test -f '\(root.path)/wrapper-mounted'; then echo 3:3; else echo 4:4; fi;;
                  *) exit 9;;
                esac;;
              *) exit 9;;
            esac;;
          mount)
            test "$1" = --bind || exit 1; source=$2; target=$3
            printf 'mount %s\\n' "$target" >> '\(log.path)'
            if test "$target" = '\(target.path)'; then
              if test '\(fault)' = cleanup-hash-fails; then touch '\(root.path)/hash-fails'; exit 1; fi
              test '\(fault)' != profile-fails || exit 1; touch '\(root.path)/profile-mounted'
            else
              test '\(fault)' != wrapper-fails && test '\(fault)' != cleanup-stat-fails || exit 1; touch '\(root.path)/wrapper-mounted'
            fi
            printf 'tmpfs %s tmpfs rw 0 0\\n' "$target" >> '\(mounts.path)' ;;
          umount)
            printf 'unmount %s\\n' "$1" >> '\(log.path)'
            if test "$1" = '\(target.path)'; then rm -f '\(root.path)/profile-mounted'; else rm -f '\(root.path)/wrapper-mounted'; fi
            /usr/bin/awk -v p="$1" '$2!=p' '\(mounts.path)' > '\(mounts.path).new'; mv '\(mounts.path).new' '\(mounts.path)' ;;
          *) exec "$op" "$@";;
        esac
        """
        let busybox = runtime.appendingPathComponent("busybox"); try Data(shim.utf8).write(to: busybox)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        let sourceScript = try SNESHakchiTemporaryMount.script(nonce: nonce, runtimeSHA256: runtimeHash)
        let script = sourceScript.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
            .replacingOccurrences(of: "M=/mnt", with: "M=" + root.path)
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path)
            .replacingOccurrences(of: "/var/lib", with: data.path)
            .replacingOccurrences(of: "/etc/init.d/S81clover-mcp", with: initFile.path)
            .replacingOccurrences(of: "/proc/mounts", with: mounts.path)
        let file = root.appendingPathComponent("mount.sh"); try Data(script.utf8).write(to: file)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = [file.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        #expect(try Data(contentsOf: sentinel) == Data("existing save".utf8))
        if fault == "valid" {
            #expect(p.terminationStatus == 0)
            #expect(output == "mount \(target.path)\nmount \(initFile.path)\n")
            #expect(try Data(contentsOf: copiedReturn) == Data(returnScript.utf8))
        } else {
            #expect(p.terminationStatus != 0)
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("profile-mounted").path) == (["already-profile", "cleanup-stat-fails"].contains(fault)))
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("wrapper-mounted").path) == (fault == "already-wrapper"))
            if fault == "identity-stat-fails" { #expect(output.isEmpty) }
            if fault == "cleanup-stat-fails" { #expect(output == "mount \(target.path)\n") }
            if fault == "cleanup-hash-fails" {
                #expect(!FileManager.default.fileExists(atPath: runtime.appendingPathComponent("temporary-game-return.lock").path))
                #expect(FileManager.default.fileExists(atPath: copiedReturn.path))
            }
            if fault == "wrapper-fails" { #expect(output == "mount \(target.path)\nmount \(initFile.path)\nunmount \(target.path)\n") }
            if ["game-running", "lookup-fails", "manager-running", "already-profile", "already-wrapper", "persistent-runtime", "foreign-source-device", "foreign-runtime-device", "existing-return"].contains(fault) { #expect(output.isEmpty) }
            if fault == "existing-return" { #expect(try Data(contentsOf: copiedReturn) == Data("keep existing".utf8)) }
            if !["already-wrapper", "existing-return", "cleanup-stat-fails", "cleanup-hash-fails"].contains(fault) { #expect(!FileManager.default.fileExists(atPath: copiedReturn.path)) }
        }
    }
}
