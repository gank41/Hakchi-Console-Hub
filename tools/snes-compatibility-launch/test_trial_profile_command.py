#!/usr/bin/env python3
"""Exercise the diagnostic frame with an isolated host-only temporary root."""
import hashlib
import os
import pathlib
import subprocess
import sys
import tempfile

nonce = "01234567-89AB-CDEF-0123-456789ABCDEF"
challenge = "11111111-2222-3333-4444-555555555555"
with tempfile.TemporaryDirectory(prefix="hc-trial-profile-command-") as tmp:
    root = pathlib.Path(tmp)
    profile = root / ("swifthakchi-hakchi-game-" + nonce) / "profile"
    profile.mkdir(mode=0o700, parents=True)
    profile.parent.chmod(0o700)
    env = dict(os.environ, HC_PROFILE_TEST_ROOT=tmp)
    def run(*args):
        return subprocess.run([sys.argv[1], *args], env=env, capture_output=True, timeout=10)
    expected_prefix = ("SWIFTHAKCHI_TRIAL_SRAM_OBSERVATION_V1\nNONCE=" + nonce +
                       "\nCHALLENGE=" + challenge + "\n")
    absent = run(nonce, challenge)
    assert absent.returncode == 0 and absent.stdout.decode() == expected_prefix + "PRESENT=0\nSIZE=0\nSHA256=-\nEND\n"
    save = profile / "alien3.srm"
    save.write_bytes(b"abc")
    save.chmod(0o600)
    present = run(nonce, challenge)
    expected_hash = hashlib.sha256(b"abc").hexdigest()
    assert present.returncode == 0 and present.stdout.decode() == expected_prefix + "PRESENT=1\nSIZE=3\nSHA256=" + expected_hash + "\nEND\n"
    def descriptor():
        return run(nonce, challenge, "--descriptor-save")
    # Both saves may be present. Never mistake one player's data for the other's.
    result = descriptor()
    assert result.returncode == 0 and result.stdout == absent.stdout
    fd_save = profile / "200.srm"
    fd_save.write_bytes(b"zelda")
    fd_save.chmod(0o600)
    result = descriptor()
    digest = hashlib.sha256(b"zelda").hexdigest()
    assert result.returncode == 0 and result.stdout.decode() == expected_prefix + f"PRESENT=1\nSIZE=5\nSHA256={digest}\nEND\n"
    assert run(nonce, challenge).stdout == present.stdout
    fd_save.unlink()
    fd_save.symlink_to(save)
    assert descriptor().returncode != 0
    for args in [("../bad", challenge), (nonce, "bad"), (nonce,), (nonce, challenge, "extra")]:
        failed = run(*args)
        assert failed.returncode != 0 and not failed.stdout
    save.unlink()
    save.symlink_to("/etc/passwd")
    failed = run(nonce, challenge)
    assert failed.returncode != 0 and not failed.stdout
