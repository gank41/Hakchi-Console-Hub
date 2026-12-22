#!/usr/bin/env python3
"""Exercise real host RetroArch save paths using a caller-supplied SRAM game.

This never accesses a console. It writes only to a new private output folder;
do not supply or commit copyrighted game files to the repository. The player
and core must be trusted local macOS builds of the versions under investigation.
"""
import argparse
import fcntl
import os
from pathlib import Path
import signal
import subprocess
import time


def run(player, core, game_fd, root, explicit, seed=None, append=False):
    root.mkdir(mode=0o700)
    config = root / "retroarch.cfg"
    configured_save = root / "missing" if append else root
    config.write_text("\n".join([
        'video_driver = "null"', 'audio_driver = "null"', 'input_driver = "null"',
        'menu_driver = "rgui"', 'config_save_on_exit = "false"',
        'savestate_auto_save = "false"', 'savestate_auto_load = "false"',
        'auto_overrides_enable = "false"', 'history_list_enable = "false"',
        'autosave_interval = "0"', f'savefile_directory = "{configured_save}"',
        f'savestate_directory = "{root}"', 'savefiles_in_content_dir = "false"',
        'savestates_in_content_dir = "false"', 'sort_savefiles_enable = "false"',
        'sort_savestates_enable = "false"', "",
    ]))
    if seed is not None:
        (root / f"{game_fd}.srm").write_bytes(seed)
    env = dict(os.environ, HOME=str(root), XDG_CONFIG_HOME=str(root),
               XDG_CACHE_HOME=str(root), XDG_DATA_HOME=str(root))
    args = [str(player), "-v", "-c", str(config), "-L", str(core)]
    config_fd = None
    if append:
        override = root / "override.cfg"
        override.write_text(f'savefile_directory = "{root}"\n'
                            'savefiles_in_content_dir = "false"\n'
                            'sort_savefiles_enable = "false"\n'
                            'auto_overrides_enable = "false"\n'
                            'config_save_on_exit = "false"\n')
        os.chmod(override, 0o600)
        config_fd = os.open(override, os.O_RDONLY | os.O_NOFOLLOW)
        override.unlink()
        args += ["--appendconfig", f"/dev/fd/{config_fd}"]
    if explicit:
        args += ["-s", str(root / "requested.srm")]
    args += [f"/dev/fd/{game_fd}"]
    try:
        with (root / "player.log").open("w") as log:
            inherited = (game_fd,) if config_fd is None else (game_fd, config_fd)
            process = subprocess.Popen(args, env=env, pass_fds=inherited,
                                       stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT)
            time.sleep(5)
            running = process.poll() is None
            if running:
                process.send_signal(signal.SIGTERM)
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
    finally:
        if config_fd is not None:
            os.close(config_fd)
    log = (root / "player.log").read_text(errors="replace")
    if not running or f"Loading content file: /dev/fd/{game_fd}" not in log:
        raise SystemExit("Host player did not run the descriptor-backed game; inspect its private log.")
    return root / ("requested.srm" if explicit else f"{game_fd}.srm"), log


def main():
    p = argparse.ArgumentParser()
    for name in ("player", "core", "game", "output"):
        p.add_argument("--" + name, type=Path, required=True)
    args = p.parse_args()
    if args.output.exists() or args.output.is_symlink():
        raise SystemExit("Choose a new output directory.")
    args.output.mkdir(mode=0o700, parents=False)
    fd = os.open(args.game, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        explicit, explicit_log = run(args.player, args.core, fd, args.output / "explicit", True)
        configured, configured_log = run(args.player, args.core, fd, args.output / "configured", False)
        appended, append_log = run(args.player, args.core, fd, args.output / "appended", False, append=True)
        if not configured.is_file() or configured.stat().st_size < 108:
            raise SystemExit("The selected game did not produce an SRAM file large enough for the reload check.")
        seed = bytearray(configured.read_bytes())
        seed[100:108] = b"HCTEST42"
        second_fd = fcntl.fcntl(fd, fcntl.F_DUPFD, max(100, fd + 1))
        try:
            reloaded, reload_log = run(args.player, args.core, second_fd, args.output / "reloaded", False, seed)
        finally:
            os.close(second_fd)
    finally:
        os.close(fd)
    if (explicit.exists() or "Failed to save SRAM" not in explicit_log or
            not configured.is_file() or configured.stat().st_size == 0 or
            "Failed to save SRAM" in configured_log or not reloaded.is_file() or
            reloaded.read_bytes()[100:108] != b"HCTEST42" or "Failed to save SRAM" in reload_log or
            not appended.is_file() or appended.stat().st_size == 0 or "Failed to save SRAM" in append_log):
        raise SystemExit("Observed save behavior differs from the known host result; inspect the private logs.")
    print("Host RetroArch ignored the explicit filename; its configured directory saved using the descriptor number.")
    print("A synthetic marker survived a reload with a different descriptor number.")
    print("A read-only unlinked append configuration selected the temporary save directory.")
    print("This is not a test of the SNES binary, kernel, persistence, or recovery.")


if __name__ == "__main__":
    main()
