import Foundation
import Testing
import SwiftHakchiCore
@testable import SwiftHakchi

@MainActor struct SNESHakchiTemporaryMenuSwitchTests {
    @Test(arguments: ["valid", "game-running", "pidof-error", "pidof-empty-success", "pidof-error-output", "manager-lookup-after-stop", "ui-lookup-after-stop", "late-direct-owner", "late-owner-before-ui", "return-hash-fails", "wrong-mcp", "wrong-ui-parent", "missing-framebuffer", "mount-fails", "mount-fails-clean", "restart-fails", "post-release-lock", "release-interrupted", "ui-exits-with-manager", "ui-term-fails-once", "ui-term-stuck", "ui-fb-closes", "truncated-return"])
    func switchesOnlyVerifiedMenuAndRecoversOnFailure(_ fault: String) throws {
        try exerciseSwitch(fault)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_UPSTREAM_HMOD_ARCHIVE"] != nil && ProcessInfo.processInfo.environment["HC_MENU_SIGNAL_OWNER"] != nil),
          arguments: ["direct-valid", "direct-tampered-player", "direct-changed-after-first"])
    func switchesOnlyVerifiedDirectPlayer(_ fault: String) throws {
        try exerciseSwitch(fault)
    }
    private func exerciseSwitch(_ fault: String) throws {
        let direct = fault.hasPrefix("direct-")
        let env = ProcessInfo.processInfo.environment
        let modules = try direct ? SNESHakchiModuleRelease.fromLocalArchive(URL(fileURLWithPath: try #require(env["HC_UPSTREAM_HMOD_ARCHIVE"]))) : nil
        let owner = try direct ? Data(contentsOf: URL(fileURLWithPath: try #require(env["HC_MENU_SIGNAL_OWNER"]))) : nil
        let root = try testDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (initial, originals) = try SNESLibraryMaterialTests().fixture(root, count: 1), row = initial.rows[0]
        let special = SNESLibraryCompatibility.Row(game: row.game, source: row.source, prepared: nil,
            issue: "Needs support", matches: [], evidence: .distinct, preparationError: .unsupportedCartridge)
        let review = SNESLibraryCompatibility(rows: [special], stockCodes: initial.stockCodes)
        let draft = try SNESLibraryReviewDraft(review: review, originals: originals, cache: SNESLibraryObjectCache.prepare(review: review),
            selected: [row.game.code], structure: .init(), order: .title)
        let artwork = SNESLibraryMenu.NavigationArtwork(more: oneGameSyntheticArt(), back: oneGameSyntheticArt(), custom: [:])
        let menu = try draft.hakchiModuleMenu(artwork: artwork), nonce = UUID(), challenge = UUID()
        let inventory = SNESLibraryInventoryTests(), observed = UUID(), before = try inventory.parse(inventory.frame(challenge: observed), challenge: observed)
        let runtime = root.appendingPathComponent("runtime"), data = root.appendingPathComponent("data"), temp = root.appendingPathComponent("temp")
        let proc = root.appendingPathComponent("proc"), mounts = root.appendingPathComponent("mounts"), log = root.appendingPathComponent("log")
        let initFile = root.appendingPathComponent("init")
        let mcp = root.appendingPathComponent("mcp"), ui = root.appendingPathComponent("ui")
        for directory in [runtime, data.appendingPathComponent("clover/profiles/0"), temp, proc.appendingPathComponent("101"), proc.appendingPathComponent("200/fd")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data("101\n".utf8).write(to: mcp); try Data("200\n".utf8).write(to: ui)
        func processStat(_ pid: Int, _ name: String, _ parent: Int, _ birth: Int) -> Data {
            Data(("\(pid) (\(name.prefix(15))) S \(parent) " + Array(repeating: "0", count: 17).joined(separator: " ") + " \(birth)\n").utf8)
        }
        try processStat(101, "clover-mcp", 1, 10).write(to: proc.appendingPathComponent("101/stat"))
        try processStat(200, "ReedPlayer-Clover", fault == "wrong-ui-parent" ? 999 : 101, 20).write(to: proc.appendingPathComponent("200/stat"))
        if fault != "missing-framebuffer" { try FileManager.default.createSymbolicLink(atPath: proc.appendingPathComponent("200/fd/3").path, withDestinationPath: "/dev/fb0") }
        try Data("42\n".utf8).write(to: runtime.appendingPathComponent("daemon.pid"))
        try Data("fixture".utf8).write(to: initFile); try Data("fixture".utf8).write(to: runtime.appendingPathComponent("menu-wrapper"))
        let manifest = Data("runtime manifest".utf8); try manifest.write(to: runtime.appendingPathComponent("runtime-files.sha256"))
        let runtimeHash = BackupManifest.digest(manifest)
        let expected = SNESStartupTrialExpectation(hwid: before.hwid, runtimeSHA256: runtimeHash, wrapperSHA256: String(repeating: "c", count: 64), deviceVersion: 0x6a0c, menuWrapperSHA256: String(repeating: "d", count: 64))
        let inputs = modules.flatMap { modules in owner.map { SNESHakchiTemporaryGameDelivery.DirectInputs(modules: modules, owner: $0) } }
        let stage = try SNESHakchiTemporaryGameDelivery.prepare(menu: menu, code: row.game.code, nonce: nonce, expected: expected, challenge: challenge, direct: inputs)
        let game = stage.game, staged = temp.appendingPathComponent("swifthakchi-hakchi-game-" + nonce.uuidString)
        for directory in [staged.appendingPathComponent("menu/" + game.code), staged.appendingPathComponent("profiles/" + game.code), staged.appendingPathComponent("profile/input"), staged.appendingPathComponent("profile/output")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let files: [(String, Data)] = [("launch", game.launcher), ("return", Data(try SNESHakchiTemporaryReturn.script(nonce: nonce, runtimeSHA256: runtimeHash).utf8)),
            ("mount", Data(try SNESHakchiTemporaryMount.script(nonce: nonce, runtimeSHA256: runtimeHash).utf8)),
            ("restart", Data(try SNESHakchiTemporaryMenuRestart.script(nonce: nonce, runtimeSHA256: runtimeHash).utf8)),
            (stage.romName, game.rom), ("ready", stage.receipt), ("menu/" + game.code + "/" + game.code + ".desktop", game.desktop),
            ("menu/" + game.code + "/" + game.code + ".png", game.artwork), ("menu/" + game.code + "/" + game.code + "_small.png", game.thumbnail)]
        for (name, bytes) in files { let file = staged.appendingPathComponent(name); try bytes.write(to: file); try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path) }
        let loader = Data("#!/bin/sh\nexit 0\n".utf8); try loader.write(to: runtime.appendingPathComponent("hakchi-module-loader"))
        try Data("dp-shvc\n".utf8).write(to: root.appendingPathComponent("boardtype")); try Data("USA\n".utf8).write(to: root.appendingPathComponent("REGION"))
        let mountRoot = root.appendingPathComponent("mnt"), run = root.appendingPathComponent("run")
        try FileManager.default.createDirectory(at: mountRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        try Data("/dev/mapper/root-crypt / squashfs ro 0 0\n/dev/nandc \(data.path) ext4 rw 0 0\ntmpfs \(temp.path) tmpfs rw 0 0\ntmpfs \(mountRoot.path) tmpfs rw 0 0\ntmpfs \(run.path) tmpfs rw 0 0\ntmpfs \(initFile.path) tmpfs rw 0 0\n".utf8).write(to: mounts)
        let shim = """
        #!/bin/sh
        op=$1; shift
        case "$op" in
          sha256sum) if test "$1" = -c; then exit 0; fi; if test '\(fault)' = return-hash-fails && test "$1" = '\(runtime.path)/temporary-game-return'; then exit 2; fi; if test "$1" = '\(run.path)/swifthakchi/compat/retroarch.cfg' && test -f '\(root.path)/changed-between-checks'; then touch '\(root.path)/changed-config-rechecked'; fi; exec /usr/bin/shasum -a 256 "$@";;
          uname) echo 3.4.113;; devmem) echo 0x11111111;;
          stat) shift; fmt=$1; path=$2; case "$fmt" in %u) echo 0;; %h) /usr/bin/stat -f '%l' "$path";; %d) /usr/bin/stat -f '%d' "$path";; %s) /usr/bin/stat -f '%z' "$path";; '%d:%i') echo 1:4;; *) exit 9;; esac;;
          pidof) case "$1" in
            clover-mcp) if test ! -s '\(mcp.path)'; then test '\(fault)' != manager-lookup-after-stop || exit 2; exit 1; fi; cat '\(mcp.path)';;
            ReedPlayer-Clover) if test ! -s '\(ui.path)'; then test '\(fault)' != ui-lookup-after-stop || exit 2; exit 1; fi; cat '\(ui.path)';;
            trial-menu-owne) if test '\(fault)' = late-direct-owner || test '\(fault)' = late-owner-before-ui; then
                count=0; test ! -f '\(root.path)/owner-count' || count=$(cat '\(root.path)/owner-count')
                count=$((count+1)); printf '%s' "$count" > '\(root.path)/owner-count'
                limit=4; test '\(fault)' != late-owner-before-ui || limit=5
                if test "$count" -gt "$limit"; then echo 999; else exit 1; fi
              else exit 1; fi;;
            retroarch) if test '\(fault)' = game-running; then echo 999;
              elif test '\(fault)' = pidof-error || test '\(fault)' = pidof-empty-success || test '\(fault)' = pidof-error-output; then
                count=0; test ! -f '\(root.path)/pidof-count' || count=$(cat '\(root.path)/pidof-count')
                count=$((count+1)); printf '%s' "$count" > '\(root.path)/pidof-count'
                test "$count" -gt 4 || exit 1
                if test '\(fault)' = pidof-error; then exit 2; fi
                if test '\(fault)' = pidof-empty-success; then exit 0; fi
                echo 999; exit 1
              else exit 1; fi;; *) exit 1;; esac;;
          readlink) case "$2" in
            '\(proc.path)/101/exe') if test '\(fault)' = wrong-mcp; then echo /usr/bin/foreign; else echo /usr/bin/clover-mcp; fi;;
            '\(proc.path)/200/exe') echo /usr/bin/ReedPlayer-Clover;;
            '\(proc.path)/200/fd/3') echo /dev/fb0;;
            '\(proc.path)/42/exe') echo '\(runtime.path)/ld-linux-armhf.so.3';;
            *) exit 9;; esac;;
          kill) printf 'kill %s %s\\n' "$1" "$2" >> '\(log.path)'; case "$1:$2" in
            -KILL:101) : > '\(mcp.path)'; if test '\(fault)' = ui-exits-with-manager; then : > '\(ui.path)'; rm '\(proc.path)/200/stat'; else /usr/bin/sed 's/) S 101 /) S 1 /' '\(proc.path)/200/stat' > '\(proc.path)/200/next'; mv '\(proc.path)/200/next' '\(proc.path)/200/stat'; if test '\(fault)' = ui-fb-closes; then rm '\(proc.path)/200/fd/3'; fi; fi;;
            -TERM:200) if test '\(fault)' = ui-term-fails-once && test ! -f '\(root.path)/ui-term-failed'; then touch '\(root.path)/ui-term-failed'; exit 1; fi; if test '\(fault)' != ui-term-stuck; then : > '\(ui.path)'; fi;;
            -KILL:200) : > '\(ui.path)';; *) exit 9;; esac;;
          mkdir) if test '\(fault)' = direct-changed-after-first && test "$3" = '\(runtime.path)/menu-change.lock'; then
              mkdir "$@" || exit 1; printf changed > '\(run.path)/swifthakchi/compat/retroarch.cfg' || exit 1
              touch '\(root.path)/changed-between-checks' || exit 1; exit 0
            fi; exec mkdir "$@";;
          rmdir) if test '\(fault)' = release-interrupted && test ! -f '\(root.path)/release-interrupted'; then
              rmdir "$1"; mkdir "$1"; touch '\(root.path)/release-interrupted'; kill -TERM "$PPID"; exit 0
            fi; exec rmdir "$@";;
          sh) case "$1" in
            '\(runtime.path)/hakchi-module-loader') exit 0;;
            '\(staged.path)/mount') printf 'mount temporary\\n' >> '\(log.path)'; test '\(fault)' != mount-fails-clean || exit 1; if test '\(fault)' = truncated-return; then printf short > '\(runtime.path)/temporary-game-return'; exit 1; fi; cp '\(staged.path)/return' '\(runtime.path)/temporary-game-return'; test '\(fault)' != mount-fails && test '\(fault)' != return-hash-fails || exit 1;;
            '\(staged.path)/restart') printf 'restart temporary\\n' >> '\(log.path)'; test '\(fault)' != restart-fails || exit 1; if test '\(fault)' = post-release-lock; then mkdir '\(runtime.path)/menu-change.lock'; fi; echo 102 > '\(mcp.path)';;
            '\(runtime.path)/temporary-game-return'|'\(runtime.path)/menu-wrapper') printf 'recover normal\\n' >> '\(log.path)'; echo 102 > '\(mcp.path)';;
            *) exit 9;; esac;;
          sleep) exit 0;;
          *) exec "$op" "$@";;
        esac
        """
        let busybox = runtime.appendingPathComponent("busybox"); try Data(shim.utf8).write(to: busybox); try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: busybox.path)
        let sentinel = data.appendingPathComponent("clover/profiles/0/save"); try Data("keep".utf8).write(to: sentinel)
        var proof: SNESHakchiTemporaryGameHandoff.DirectProof?
        if let modules, let owner {
            let playerChallenge = UUID()
            let player = try SNESHakchiTemporaryDirectDelivery.prepare(menu: menu, code: row.game.code, modules: modules, owner: owner,
                nonce: nonce, stageChallenge: challenge, stageReceipt: stage.receipt, expected: expected, challenge: playerChallenge, directEntry: true)
            for (name, file) in player.plan.moduleFiles {
                let target = runtime.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.bytes.write(to: target)
                if file.executable { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path) }
            }
            for (name, file) in player.plan.files {
                let target = run.appendingPathComponent("swifthakchi/" + name)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.bytes.write(to: target)
                if file.executable { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path) }
            }
            try player.receipt.write(to: run.appendingPathComponent("swifthakchi/ready"))
            if fault == "direct-tampered-player" { try Data("changed".utf8).write(to: run.appendingPathComponent("swifthakchi/compat/retroarch.cfg")) }
            proof = .init(modules: modules, owner: owner, challenge: playerChallenge, receipt: player.receipt)
        }
        let request = try SNESHakchiTemporaryMenuSwitch.prepare(menu: menu, code: row.game.code, nonce: nonce, stageChallenge: challenge,
            stageReceipt: stage.receipt, expected: expected, mcpPID: 101, daemonPID: 42, challenge: UUID(), direct: proof)
        if fault == "valid" {
            #expect(throws: (any Error).self) {
                try SNESHakchiTemporaryMenuSwitch.prepare(menu: menu, code: row.game.code, nonce: nonce, stageChallenge: challenge,
                    stageReceipt: Data("wrong".utf8), expected: expected, mcpPID: 101, daemonPID: 42, challenge: UUID())
            }
            #expect(throws: (any Error).self) {
                try SNESHakchiTemporaryMenuSwitch.prepare(menu: menu, code: row.game.code, nonce: nonce, stageChallenge: challenge,
                    stageReceipt: stage.receipt, expected: expected, mcpPID: 42, daemonPID: 42, challenge: UUID())
            }
            #expect(throws: (any Error).self) { try request.requireReceipt(request.receipt + Data("extra".utf8)) }
        }
        let script = request.script.replacingOccurrences(of: "T=/tmp", with: "T=" + temp.path)
            .replacingOccurrences(of: "M=/mnt", with: "M=" + mountRoot.path)
            .replacingOccurrences(of: "U=/run", with: "U=" + run.path)
            .replacingOccurrences(of: "/run/swifthakchi", with: run.appendingPathComponent("swifthakchi").path)
            .replacingOccurrences(of: "/tmp/swifthakchi-hakchi-game-" + nonce.uuidString, with: staged.path)
            .replacingOccurrences(of: "P=/proc", with: "P=" + proc.path)
            .replacingOccurrences(of: "/proc/mounts", with: mounts.path)
            .replacingOccurrences(of: "/mnt/swifthakchi", with: runtime.path).replacingOccurrences(of: "/var/lib", with: data.path)
            .replacingOccurrences(of: "/etc/init.d/S81clover-mcp", with: initFile.path)
            .replacingOccurrences(of: "/etc/clover", with: root.path).replacingOccurrences(of: "/proc/", with: proc.path + "/")
            .replacingOccurrences(of: "440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6", with: BackupManifest.digest(Data(shim.utf8)))
            .replacingOccurrences(of: SNESHakchiModuleDelivery.loaderSHA256, with: BackupManifest.digest(loader))
        let file = root.appendingPathComponent("switch.sh"); try Data(script.utf8).write(to: file)
        let process = Process(), stdout = Pipe(); process.executableURL = URL(fileURLWithPath: "/bin/sh"); process.arguments = [file.path]
        let errorPath = root.appendingPathComponent("stderr"); FileManager.default.createFile(atPath: errorPath.path, contents: nil)
        let stderr = try FileHandle(forWritingTo: errorPath); defer { try? stderr.close() }
        process.standardOutput = stdout; process.standardError = stderr
        try process.run(); let response = stdout.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        let diagnostics = String(decoding: try Data(contentsOf: errorPath).suffix(2500), as: UTF8.self)
        #expect(try Data(contentsOf: sentinel) == Data("keep".utf8))
        if ["valid", "direct-valid", "post-release-lock", "ui-exits-with-manager", "ui-term-stuck", "ui-fb-closes"].contains(fault) {
            #expect(process.terminationStatus == 0 && response == request.receipt, "\(diagnostics)")
            let uiStop = fault == "ui-exits-with-manager" ? "" : fault == "ui-term-stuck" ? "kill -TERM 200\nkill -KILL 200\n" : "kill -TERM 200\n"
            #expect(output == "kill -KILL 101\n\(uiStop)mount temporary\nrestart temporary\n")
            if fault == "post-release-lock" { #expect(FileManager.default.fileExists(atPath: runtime.appendingPathComponent("menu-change.lock").path)) }
        } else {
            #expect(process.terminationStatus != 0 && response.isEmpty)
            if ["direct-tampered-player", "direct-changed-after-first", "game-running", "pidof-error", "pidof-empty-success", "pidof-error-output", "late-direct-owner", "wrong-mcp", "wrong-ui-parent", "missing-framebuffer"].contains(fault) { #expect(output.isEmpty) }
            if fault == "late-owner-before-ui" {
                #expect(output.contains("kill -KILL 101\n"))
                #expect(!output.contains("kill -TERM 200") && !output.contains("mount temporary") && !output.contains("restart temporary"))
            }
            if fault == "return-hash-fails" { #expect(output.contains("recover normal")) }
            if ["manager-lookup-after-stop", "ui-lookup-after-stop"].contains(fault) {
                #expect(output.contains("kill -KILL 101\n"))
                #expect(!output.contains("mount temporary") && !output.contains("restart temporary") && !output.contains("recover normal"))
            }
            if fault == "direct-changed-after-first" {
                #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("changed-between-checks").path))
                #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("changed-config-rechecked").path))
            }
            if ["mount-fails", "mount-fails-clean", "restart-fails", "ui-term-fails-once", "truncated-return"].contains(fault) { #expect(output.contains("recover normal")) }
            if fault == "release-interrupted" { #expect(FileManager.default.fileExists(atPath: runtime.appendingPathComponent("menu-change.lock").path)) }
        }
    }
}
