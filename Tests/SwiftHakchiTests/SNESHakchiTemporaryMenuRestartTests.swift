import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

struct SNESHakchiTemporaryMenuRestartTests {
    @Test(arguments: ["valid", "stock-valid", "stock-bad-config", "start-fails", "start-spawn-fails", "start-postcheck-fails", "start-ui-fails", "start-ui-exits", "start-ui-term-fails-once", "start-ui-fb-closes", "start-ui-stuck", "start-orphan-fails", "start-orphan-foreign", "start-manager-dies-during-identity", "start-manager-dies-before-ui", "start-ui-disappears", "start-foreign-ui", "config-bind-fails", "game-running", "lookup-fails", "manager-lookup-fails", "ui-lookup-fails", "foreign-config", "reused-manager", "daemon-manager", "foreign-manager"])
    func restartsTemporaryMenuOrRequestsRecovery(_ fault: String) throws {
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let nonce = UUID(), runtime = root.appendingPathComponent("runtime"), data = root.appendingPathComponent("data")
        let temp = root.appendingPathComponent("tmp"), game = temp.appendingPathComponent("swifthakchi-hakchi-game-" + nonce.uuidString)
        let profile = data.appendingPathComponent("clover/profiles/0"), source = game.appendingPathComponent("profiles")
        let menu = game.appendingPathComponent("menu"), initFile = root.appendingPathComponent("init")
        let proc = root.appendingPathComponent("proc")
        let target = root.appendingPathComponent("mcp.desktop"), mounts = root.appendingPathComponent("mounts")
        let log = root.appendingPathComponent("log"), running = root.appendingPathComponent("running"), uiRunning = root.appendingPathComponent("ui-running")
        for directory in [runtime, profile, source, menu] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: proc.appendingPathComponent("777"), withIntermediateDirectories: true)
        try Data(("777 (clover-mcp) S 1 " + Array(repeating: "0", count: 17).joined(separator: " ") + " 30\n").utf8).write(to: proc.appendingPathComponent("777/stat"))
        try FileManager.default.createDirectory(at: proc.appendingPathComponent("888/fd"), withIntermediateDirectories: true)
        let uiParent = ["start-orphan-fails", "start-orphan-foreign"].contains(fault) ? 1 : fault == "start-foreign-ui" ? 999 : 777
        try Data(("888 (ReedPlayer-Clov) S \(uiParent) " + Array(repeating: "0", count: 17).joined(separator: " ") + " 31\n").utf8).write(to: proc.appendingPathComponent("888/stat"))
        try FileManager.default.createSymbolicLink(atPath: proc.appendingPathComponent("888/fd/3").path, withDestinationPath: "/dev/fb0")
        let template = Data("[Application]\nGamesFolder = /usr/share/games\n".utf8)
        try template.write(to: runtime.appendingPathComponent("mcp-template"))
        try (fault == "stock-bad-config" ? Data("changed".utf8) : template).write(to: target)
        if !["stock-valid", "stock-bad-config"].contains(fault) { try Data("original selection".utf8).write(to: runtime.appendingPathComponent("mcp-selected")) }
        for name in ["menu-wrapper", "original-menu-init"] { try Data("fixture".utf8).write(to: runtime.appendingPathComponent(name)) }
        try Data("fixture".utf8).write(to: initFile)
        let manifest = Data("fixture manifest".utf8); try manifest.write(to: runtime.appendingPathComponent("runtime-files.sha256"))
        let returnScript = try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: BackupManifest.digest(manifest))
        try Data(returnScript.utf8).write(to: runtime.appendingPathComponent("temporary-game-return"))
        let otherConfig = ["stock-valid", "stock-bad-config"].contains(fault) ? "" : fault == "foreign-config" ? "tmpfs \(target.path) ext4 rw 0 0\n" : "tmpfs \(target.path) tmpfs rw 0 0\n"
        try Data("tmpfs \(temp.path) tmpfs rw 0 0\ntmpfs \(root.path) tmpfs rw 0 0\ntmpfs \(profile.path) tmpfs rw 0 0\ntmpfs \(initFile.path) tmpfs rw 0 0\ntmpfs \(initFile.path) tmpfs rw 0 0\n\(otherConfig)".utf8).write(to: mounts)
        let shim = """
        #!/bin/sh
        op=$1; shift
        case "$op" in
          sha256sum) if test "$1" = -c; then exit 0; fi; exec /usr/bin/shasum -a 256 "$@";;
          pidof) case "$1" in
            clover-mcp) if test ! -s '\(running.path)'; then test '\(fault)' != manager-lookup-fails || exit 2; exit 1; fi; cat '\(running.path)';;
            ReedPlayer-Clover) if test -f '\(root.path)/ui-killed'; then if test -f '\(root.path)/ui-kill-waited'; then rm -f '\(uiRunning.path)'; else touch '\(root.path)/ui-kill-waited'; fi; fi; if test ! -s '\(uiRunning.path)'; then test '\(fault)' != ui-lookup-fails || exit 2; exit 1; fi; cat '\(uiRunning.path)';;
            retroarch) if test '\(fault)' = game-running; then echo 999; elif test '\(fault)' = lookup-fails; then exit 2; else exit 1; fi;;
            *) exit 1;; esac;;
          readlink) case "$2" in /proc/777/exe|'\(proc.path)/777/exe') if test '\(fault)' = start-manager-dies-during-identity && test ! -f '\(root.path)/manager-died'; then touch '\(root.path)/manager-died'; rm -f '\(running.path)'; /usr/bin/sed 's/) S 777 /) S 1 /' '\(proc.path)/888/stat' > '\(proc.path)/888/next'; mv '\(proc.path)/888/next' '\(proc.path)/888/stat'; exit 1; fi; if test '\(fault)' = foreign-manager; then echo /usr/bin/foreign; else echo /usr/bin/clover-mcp; fi;;
            '\(proc.path)/888/exe') if test '\(fault)' = start-manager-dies-before-ui && test ! -f '\(root.path)/manager-died'; then touch '\(root.path)/manager-died'; rm -f '\(running.path)'; /usr/bin/sed 's/) S 777 /) S 1 /' '\(proc.path)/888/stat' > '\(proc.path)/888/next'; mv '\(proc.path)/888/next' '\(proc.path)/888/stat'; fi; if test '\(fault)' = start-ui-disappears; then if test -f '\(root.path)/ui-seen'; then rm -f '\(uiRunning.path)'; exit 1; else touch '\(root.path)/ui-seen'; fi; fi; if test '\(fault)' = start-orphan-foreign; then echo /usr/bin/foreign; else echo /usr/bin/ReedPlayer-Clover; fi;;
            '\(proc.path)/888/fd/3') echo /dev/fb0;; *) exit 9;; esac;;
          stat) shift; fmt=$1; path=$2
            case "$fmt" in
              %u) echo 0;; %h) echo 1;; %d) echo 2;;
              '%d:%i') case "$path" in
                '\(profile.path)'|'\(source.path)') echo 1:1;;
                '\(initFile.path)'|'\(runtime.path)/temporary-game-return') echo 2:2;;
                '\(target.path)'|'\(runtime.path)/mcp-selected') echo 3:3;;
                *) exit 9;; esac;;
              *) exit 9;; esac;;
          umount) printf 'unmount %s\\n' "$1" >> '\(log.path)'; /usr/bin/awk -v p="$1" '$2!=p' '\(mounts.path)' > '\(mounts.path).new'; mv '\(mounts.path).new' '\(mounts.path)'; cp '\(runtime.path)/mcp-template' "$1";;
          mount) test "$1" = --bind || exit 1; printf 'mount %s\\n' "$3" >> '\(log.path)'; test '\(fault)' != config-bind-fails || exit 1; cp "$2" "$3"; printf 'tmpfs %s tmpfs rw 0 0\\n' "$3" >> '\(mounts.path)';;
          kill) case "$1:$2" in
            -KILL:777) printf 'stop partial 777\\n' >> '\(log.path)'; rm -f '\(running.path)'; if test '\(fault)' = start-ui-exits; then rm -f '\(uiRunning.path)'; else /usr/bin/sed 's/) S 777 /) S 1 /' '\(proc.path)/888/stat' > '\(proc.path)/888/next'; mv '\(proc.path)/888/next' '\(proc.path)/888/stat'; if test '\(fault)' = start-ui-fb-closes; then rm '\(proc.path)/888/fd/3'; fi; fi;;
            -TERM:888) printf 'stop partial ui 888\\n' >> '\(log.path)'; if test '\(fault)' = start-ui-term-fails-once && test ! -f '\(root.path)/ui-term-failed'; then touch '\(root.path)/ui-term-failed'; exit 1; fi; if test '\(fault)' != start-ui-stuck; then rm -f '\(uiRunning.path)'; fi;;
            -KILL:888) printf 'kill partial ui 888\\n' >> '\(log.path)'; touch '\(root.path)/ui-killed';;
            *) exit 9;; esac;;
          sh) if test "$1" = -e; then shift; fi; case "$1:$2" in
            *original-menu-init:start) printf 'temporary start\\n' >> '\(log.path)'; test '\(fault)' != start-fails || exit 1; case '\(fault)' in reused-manager) echo 101;; daemon-manager) echo 42;; start-orphan-fails|start-orphan-foreign) :;; *) echo 777;; esac > '\(running.path)'; if test '\(fault)' = start-postcheck-fails; then echo changed >> '\(target.path)'; fi; case '\(fault)' in start-ui-fails|start-ui-exits|start-ui-term-fails-once|start-ui-fb-closes|start-ui-stuck|start-orphan-fails|start-orphan-foreign|start-manager-dies-during-identity|start-manager-dies-before-ui|start-ui-disappears|start-foreign-ui) echo 888 > '\(uiRunning.path)'; exit 1;; start-spawn-fails) exit 1;; esac;;
            *temporary-game-return:start) printf 'recover normal menu\\n' >> '\(log.path)';;
            *) exit 9;; esac;;
          sleep) exit 0;;
          *) exec "$op" "$@";;
        esac
        """
        let busybox = runtime.appendingPathComponent("busybox"); try Data(shim.utf8).write(to: busybox)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        let sourceScript = try SNESHakchiTemporaryMenuRestart.script(nonce: nonce, runtimeSHA256: BackupManifest.digest(manifest))
        let script = sourceScript.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
            .replacingOccurrences(of: "M=/mnt", with: "M=" + root.path)
            .replacingOccurrences(of: "P=/proc", with: "P=" + proc.path)
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path)
            .replacingOccurrences(of: "/var/lib", with: data.path)
            .replacingOccurrences(of: "/etc/init.d/S81clover-mcp", with: initFile.path)
            .replacingOccurrences(of: "/usr/share/applications/clover-mcp.desktop", with: target.path)
            .replacingOccurrences(of: "/proc/mounts", with: mounts.path)
            .replacingOccurrences(of: SNESMenuAdapterScripts.mcpDesktopSHA256, with: BackupManifest.digest(template))
        let file = root.appendingPathComponent("restart.sh"); try Data(script.utf8).write(to: file)
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/bin/sh"); process.arguments = [file.path, "101", "42"]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        if ["valid", "stock-valid"].contains(fault) {
            #expect(process.terminationStatus == 0)
            let unmount = fault == "stock-valid" ? "" : "unmount \(target.path)\n"
            #expect(output == "\(unmount)mount \(target.path)\ntemporary start\n")
            #expect(try String(contentsOf: target, encoding: .utf8).contains("GamesFolder = \(menu.path)"))
        } else {
            #expect(process.terminationStatus != 0)
            if ["start-fails", "start-spawn-fails", "start-postcheck-fails", "start-ui-fails", "start-ui-exits", "start-ui-term-fails-once", "start-ui-fb-closes", "start-ui-stuck", "start-orphan-fails", "start-manager-dies-during-identity", "start-manager-dies-before-ui", "start-ui-disappears", "config-bind-fails"].contains(fault) { #expect(output.contains("recover normal menu")) }
            if ["start-spawn-fails", "start-postcheck-fails", "start-ui-fails", "start-ui-exits", "start-ui-term-fails-once", "start-ui-fb-closes", "start-ui-stuck", "start-ui-disappears"].contains(fault) { #expect(output.contains("stop partial 777")) }
            if ["start-ui-fails", "start-ui-term-fails-once", "start-ui-fb-closes", "start-ui-stuck", "start-orphan-fails", "start-manager-dies-during-identity", "start-manager-dies-before-ui"].contains(fault) { #expect(output.contains("stop partial ui 888")) }
            if fault == "start-ui-stuck" { #expect(output.contains("kill partial ui 888")) }
            if ["reused-manager", "daemon-manager", "foreign-manager", "start-foreign-ui", "start-orphan-foreign"].contains(fault) { #expect(!output.contains("stop partial")) }
            if ["game-running", "lookup-fails", "manager-lookup-fails", "ui-lookup-fails", "foreign-config", "stock-bad-config"].contains(fault) { #expect(output.isEmpty) }
        }
    }
}
