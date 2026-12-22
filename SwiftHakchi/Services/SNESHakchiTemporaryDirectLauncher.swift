import Foundation
import SwiftHakchiCore

/// Builds a shell entry for the disposable direct-player experiment. Building
/// it does not stage or launch a process.
/// Distinct numbers and eventfd types do not establish distinct underlying
/// eventfd objects or authenticate the manager.
enum SNESHakchiTemporaryDirectLauncher {
    /// Permit one repeat launch in the disposable session only. An
    /// interrupted rotation is retained and blocks another launch.
    static let temporaryReentry = #"""
    (
      set -eu
      lifecycle="$O/trial-owner-lifecycle"
      pidfile="$O/trial-emulator.pid"
      first="$O/trial-launch-1.claim"
      second="$O/trial-launch-2.claim"
      manager=$("$B" pidof clover-mcp) || exit 1
      case "$manager" in ''|*[!0-9]*|0*) exit 1;; esac
      for process in retroarch trial-menu-owne trial-menu-owner; do
        if "$B" pidof "$process" >/dev/null; then
          exit 1
        else
          rc=$?; test "$rc" = 1 || exit 1
        fi
      done
      for name in "$lifecycle.first" "$pidfile.first" "$second"; do
        test ! -e "$name" && test ! -L "$name" || exit 1
      done
      if test ! -e "$first" && test ! -L "$first"; then
        for name in "$lifecycle" "$pidfile" "$profile/alien3.srm"; do
          test ! -e "$name" && test ! -L "$name" || exit 1
        done
        "$B" mkdir -m 0700 "$first" || exit 1
        exit 0
      fi
      test -d "$first" && test ! -L "$first" || exit 1
      test "$("$B" stat -c '%u %a' "$first")" = '0 700' || exit 1
      checked_regular() {
        path=$1; limit=$2
        test -f "$path" && test ! -L "$path" || return 1
        info=$("$B" stat -c '%u %h %a %s' "$path"); set -- $info
        test "$#" = 4 && test "$1" = 0 && test "$2" = 1 || return 1
        case "$3" in ''|*[!0-7]*) return 1;; esac
        mode=$((0$3)); test "$mode" -le 511 && test "$((mode & 18))" = 0 || return 1
        case "$4" in ''|*[!0-9]*) return 1;; esac
        test "$4" -gt 0 && test "$4" -le "$limit"
      }
      checked_regular "$lifecycle" 4096
      checked_regular "$pidfile" 32
      test "$("$B" stat -c '%s' "$lifecycle")" = 134 || exit 1
      events=$("$B" cat "$lifecycle")
      test "$events" = "$(printf '%s\n' OWNER_START POWER_READY WAIT_BEGIN WAIT_DONE GAME_STARTED SIGNAL_RECEIVED TRANSITION_BEGIN GAME_REAPED TRANSITION_FINISH OWNER_RETURN)"
      prior_pid=$("$B" cat "$pidfile")
      case "$prior_pid" in ''|*[!0-9]*|0*) exit 1;; esac
      test "$prior_pid" -gt 1 && test "$prior_pid" -le 4194304
      save="$profile/alien3.srm"
      checked_regular "$save" 131072
      "$B" mkdir -m 0700 "$second" || exit 1
      for name in "$lifecycle" "$pidfile"; do
        "$B" mv -n "$name" "$name.first"
        test ! -e "$name" && test ! -L "$name" && test -f "$name.first" && test ! -L "$name.first"
      done
    )
    """# + "\n"
    /// Builds a disposable one-game entry. Staging and the menu switch remain
    /// separate operations, and no SRAM or suspend point is made persistent.
    static func entry(plan: SNESHakchiTemporaryDirectLaunch.Plan, nonce: UUID) throws -> Data {
        let assets = try checkedAssets(plan: plan, nonce: nonce)
        let manager = #"""
        case "$PPID" in ''|*[!0-9]*) exit 1;; esac
        test "$PPID" -gt 1
        test "$("$B" readlink -f "/proc/$PPID/exe")" = /usr/bin/clover-mcp
        """# + "\n"
        let saveBinding = try managerSaveArguments(gameCode: plan.gameCode)
        guard let owner = plan.files["compat/trial-menu-owner"], let rom = plan.files["compat/alien3.smc"] else { throw SNESLibraryMenu.failure() }
        let scripts = try ownerScripts(ownerSHA256: owner.sha256, romSHA256: rom.sha256)
        return Data((assets + manager + saveBinding + (try checkedDisplayArgument(plan.displayMode)) + transitionArguments + scripts.reentry + scripts.start).utf8)
    }

    /// The descriptor experiment reserves descriptor 200 for content, so its
    /// RAM save has the stable name 200.srm across the two trial launches.
    /// The original console-tested owner's script stays unchanged.
    static func ownerScripts(ownerSHA256: String, romSHA256: String) throws -> (reentry: String, start: String) {
        if ownerSHA256 == SNESRAMMenuSignalTrialBuilder.ownerSHA256 { return (temporaryReentry, startOwner) }
        guard SNESHakchiTemporaryDirectLaunch.isDescriptorOwner(ownerSHA256),
              romSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else { throw SNESLibraryMenu.failure() }
        return (temporaryReentry.replacingOccurrences(of: "alien3.srm", with: "200.srm"),
                startOwner.replacingOccurrences(of: "PATH=/usr/bin:/bin:/usr/sbin:/sbin", with: "HC_TRIAL_ROM_SHA256=" + romSHA256 + " PATH=/usr/bin:/bin:/usr/sbin:/sbin"))
    }

    /// This optional trial stages one display mode in advance; only use it
    /// when the manager requested that same mode and no frame is requested.
    static func checkedDisplayArgument(_ mode: String?) throws -> String {
        guard let mode else { return "" }
        guard ["pixel-perfect", "keep-aspect-ratio", "crt-filter"].contains(mode) else { throw SNESLibraryMenu.failure() }
        return (#"""
        display_value=0; display_seen=0
        for arg do
          if test "$display_value" = 1; then
            test "$display_seen" = 0 && test "$arg" = '__MODE__' || exit 1
            display_seen=1; display_value=0
          else
            case "$arg" in
              --video-mode) display_value=1;;
              --decorative-frame-path) exit 1;;
            esac
          fi
        done
        test "$display_value" = 0 && test "$display_seen" = 1 || exit 1
        """# + "\n").replacingOccurrences(of: "__MODE__", with: mode)
    }

    /// Validate the menu-provided save identity before claiming a session.
    /// The temporary owner still writes only to its RAM profile; this check
    /// does not enable persistent saves or authorize a console write.
    static func managerSaveArguments(gameCode: String) throws -> String {
        guard gameCode.range(of: #"^CLV-U-[A-F0-9]{5}$"#, options: .regularExpression) != nil else {
            throw SNESLibraryMenu.failure()
        }
        return (#"""
        test "$#" -le 64 || exit 1
        shape_expect=0; shape_seen=' '
        for arg do
          if test "$shape_expect" = 1; then
            test "${#arg}" -le 4096 || exit 1
            case "$arg" in --*) exit 1;; esac
            shape_expect=0
          else
            case "$arg" in
              --title-code|--video-mode|--save-data-backing-file|--save-screenshot-on-quit|--rollback-output-dir|--rollback-mode|--save-on-quit|--rollback-input-dir|--load-state-file|--replay-inputs|--decorative-frame-path|--load-time-path|--save-time-path|--wait-transition-fd|--start-transition-fd|--finish-transition-fd) ;;
              *) exit 1;;
            esac
            case "$shape_seen" in *" $arg "*) exit 1;; esac
            shape_seen="$shape_seen$arg "
            shape_expect=1
          fi
        done
        test "$shape_expect" = 0 || exit 1
        title_code=; manager_sram=; manager_save_bound=0; save_arg=; seen_title=0; seen_sram=0
        for arg do
          if test -n "$save_arg"; then
            case "$save_arg" in
              title) test "$seen_title" = 0 && test -n "$arg" || exit 1; seen_title=1; title_code=$arg;;
              sram) test "$seen_sram" = 0 && test -n "$arg" || exit 1; seen_sram=1; manager_sram=$arg;;
              *) exit 1;;
            esac
            save_arg=
          else
            case "$arg" in
              --title-code) save_arg=title;;
              --save-data-backing-file) save_arg=sram;;
            esac
          fi
        done
        test -z "$save_arg" || exit 1
        if test -n "$title_code"; then test "$title_code" = '__CODE__' || exit 1; fi
        if test -n "$manager_sram"; then
          test "$title_code" = '__CODE__' || exit 1
          test "$manager_sram" = '/var/lib/clover/profiles/0/__CODE__/cartridge.sram' || exit 1
          manager_save_bound=1
        fi
        """# + "\n").replacingOccurrences(of: "__CODE__", with: gameCode)
    }

    /// Read-only checks shared by the launch entry and the pre-switch check.
    static func checkedAssets(plan: SNESHakchiTemporaryDirectLaunch.Plan, nonce: UUID) throws -> String {
        let game = "/tmp/swifthakchi-hakchi-game-" + nonce.uuidString
        let home = "/mnt/swifthakchi/hakchi-module/libretro", profile = game + "/profile"
        let expectedEnvironment = ["HOME": home, "XDG_CONFIG_HOME": home + "/.config", "XDG_CACHE_HOME": profile,
            "XDG_DATA_HOME": profile, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "USER": "root", "LANG": "C", "LC_ALL": "C", "MALI_NOCLEAR": "1"]
        var required = Set(["compat/trial-menu-owner", "compat/retroarch", "compat/snes9x2010_libretro.so", "compat/retroarch.cfg", "compat/alien3.smc"])
        if let mode = plan.displayMode {
            guard ["pixel-perfect", "keep-aspect-ratio", "crt-filter"].contains(mode) else { throw SNESLibraryMenu.failure() }
            required.insert("compat/display-" + nonce.uuidString + ".cfg")
            if mode == "crt-filter" { required.insert("compat/scanlines-" + nonce.uuidString + ".png") }
        }
        func safe(_ path: String) -> Bool {
            !path.isEmpty && path.utf8.count < 128 && !path.split(separator: "/").contains("..") &&
                path.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 47, 95].contains($0) }
        }
        guard plan.gameRoot == game, plan.runRoot == "/run/swifthakchi", plan.moduleRoot == "/mnt/swifthakchi/hakchi-module",
              plan.configuration.home == home, plan.configuration.profile == profile, plan.configuration.environment == expectedEnvironment,
              Set(plan.files.keys) == required, let owner = plan.files["compat/trial-menu-owner"], owner.executable,
              owner.sha256 == SNESRAMMenuSignalTrialBuilder.ownerSHA256 || SNESHakchiTemporaryDirectLaunch.isDescriptorOwner(owner.sha256), !plan.moduleFiles.isEmpty,
              plan.moduleFiles.keys.allSatisfy(safe), plan.files.keys.allSatisfy(safe),
              plan.files["compat/retroarch.cfg"]?.bytes == plan.configuration.configuration else { throw SNESLibraryMenu.failure() }
        var script = #"""
        #!/bin/sh
        set -eu
        set -f
        B=/mnt/swifthakchi/busybox
        R=/mnt/swifthakchi
        O=/run/swifthakchi
        M=/mnt
        U=/run
        T=/tmp
        game=__GAME__
        home=__HOME__
        profile=__PROFILE__
        owner="$O/compat/trial-menu-owner"
        directory() { test -d "$1" && test ! -L "$1"; }
        regular() { test -f "$1" && test ! -L "$1"; }
        regular "$B"
        value=$("$B" sha256sum "$B"); test "${value%% *}" = 440b72b46c50939356768f35ea02b682176ca49ef07b3702ee75912af74aabd6
        directory "$R"; directory "$O"; directory "$O/compat"; directory "$game"; directory "$profile"
        "$B" awk -v t="$T" -v m="$M" -v u="$U" -v r="$R" -v o="$O" -v g="$game" '
          $2==t {a++;if($3!="tmpfs" || !index("," $4 ",",",rw,") || index("," $4 ",",",ro,"))bad=1}
          $2==m {b++;if($3!="tmpfs" || !index("," $4 ",",",rw,") || index("," $4 ",",",ro,"))bad=1}
          $2==u {c++;if($3!="tmpfs" || !index("," $4 ",",",rw,") || index("," $4 ",",",ro,") || index("," $4 ",",",noexec,"))bad=1}
          $2==r || index($2,r "/")==1 || $2==o || index($2,o "/")==1 || $2==g || index($2,g "/")==1 {bad=1}
          END {exit !(a==1 && b==1 && c==1 && !bad)}' /proc/mounts
        checked() { regular "$1"; value=$("$B" sha256sum "$1"); test "${value%% *}" = "$2"; }
        """# + "\n"
        var directories = Set<String>()
        for name in plan.moduleFiles.keys {
            var parts = name.split(separator: "/").map(String.init); parts.removeLast()
            for n in 1...parts.count { directories.insert(parts.prefix(n).joined(separator: "/")) }
        }
        for name in directories.sorted() { script += "directory \"$R/\(name)\"\n" }
        for name in plan.moduleFiles.keys.sorted() { script += "checked \"$R/\(name)\" '\(plan.moduleFiles[name]!.sha256)'\n" }
        for name in plan.files.keys.sorted() { script += "checked \"$O/\(name)\" '\(plan.files[name]!.sha256)'\n" }
        // RetroArch can write in the profile. A link or special file there
        // could redirect a supposedly RAM-only trial to an unrelated target.
        script += "unsafe=$(\"$B\" find \"$profile\" ! -type f ! -type d -print) || exit 1\ntest -z \"$unsafe\" || exit 1\n"
        script += "test -x \"$owner\" && test -x \"$O/compat/retroarch\" && test -x \"$O/compat/snes9x2010_libretro.so\" || exit 1\n"
        for (key, value) in [("__GAME__", game), ("__HOME__", home), ("__PROFILE__", profile)] {
            script = script.replacingOccurrences(of: key, with: value)
        }
        guard script.utf8.count <= 65536 else { throw SNESLibraryMenu.failure() }
        return script
    }
    /// Call only after authenticating the staged owner, game, configuration,
    /// paths and manager. Variables are supplied by that checked entry point.
    static let startOwner = #"""
    exec "$B" env -i "HOME=$home" "XDG_CONFIG_HOME=$home/.config" "XDG_CACHE_HOME=$profile" "XDG_DATA_HOME=$profile" \
      PATH=/usr/bin:/bin:/usr/sbin:/sbin USER=root LANG=C LC_ALL=C MALI_NOCLEAR=1 \
      "$owner" "$waitfd" "$startfd" "$finishfd"
    """# + "\n"
    static let transitionArguments = #"""
    test "$#" -le 64 || exit 1
    waitfd=; startfd=; finishfd=; role=
    for arg do
      if test -n "$role"; then
        case "$arg" in ''|*[!0-9]*|0*) exit 1;; esac
        test "${#arg}" -le 3 && test "$arg" -ge 3 && test "$arg" -le 255 || exit 1
        target=$("$B" readlink "/proc/$$/fd/$arg") || exit 1
        test "$target" = 'anon_inode:[eventfd]' || exit 1
        case "$role" in
          wait) test -z "$waitfd" || exit 1; waitfd=$arg;;
          start) test -z "$startfd" || exit 1; startfd=$arg;;
          finish) test -z "$finishfd" || exit 1; finishfd=$arg;;
          *) exit 1;;
        esac
        role=
      else
        case "$arg" in
          --wait-transition-fd) role=wait;;
          --start-transition-fd) role=start;;
          --finish-transition-fd) role=finish;;
        esac
      fi
    done
    test -z "$role" && test -n "$waitfd" && test -n "$startfd" && test -n "$finishfd" || exit 1
    test "$waitfd" != "$startfd" && test "$waitfd" != "$finishfd" && test "$startfd" != "$finishfd" || exit 1
    """# + "\n"
}
