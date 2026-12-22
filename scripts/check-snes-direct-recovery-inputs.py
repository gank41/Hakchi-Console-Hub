#!/usr/bin/env python3
"""Check the pinned ARM inspector and its source inputs without requiring Zig.

This detects source/binary drift; it does not replace a reproducible rebuild,
prove console behavior, or authorize installation or recovery.
"""
import hashlib
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXPECTED_INPUTS = "01f92170ffe177e9b63dd81554d336d09bdc31deca6ebfadf946de7563a626cb"
EXPECTED_BINARY = "767b0921934f245b3dcfa11ec79ee7811699a3f8974daf8acaff0cf17615b3f9"
RESOURCE = "SwiftHakchi/Resources/SNESCompatibilityDirectOwner/direct-recovery"
OWNER = "tools/snes-compatibility-launch/direct-owner/"
SHARED = "tools/snes-compatibility-launch/experimental-console/"
FIXED = (
    "scripts/build-snes-direct-recovery.sh",
    OWNER + "direct-pending-main.c", OWNER + "direct-pending-command.c",
    OWNER + "direct-save-pair-recovery.c", OWNER + "direct-save-inventory.c", OWNER + "direct-save-binding.c",
    SHARED + "launch-request.c",
    "vendor/mbedtls/library/sha256.c", "vendor/mbedtls/library/platform_util.c",
)


def inputs(root):
    files = [root / name for name in FIXED]
    def headers(directory):
        if directory.is_symlink() or not directory.is_dir():
            raise ValueError("Missing or linked helper include directory")
        def fail(error):
            raise error
        for current, subdirectories, names in os.walk(directory, followlinks=False, onerror=fail):
            for name in subdirectories:
                if (Path(current) / name).is_symlink():
                    raise ValueError("Linked helper include directory")
            for name in names:
                if name.endswith(".h"):
                    yield Path(current) / name
    # The first include root contains the other local include roots. Include
    # its entire header tree so nested headers cannot shadow vendor headers.
    files += list(headers(root / "tools/snes-compatibility-launch"))
    files += list(headers(root / "vendor/mbedtls/include"))
    files += list(headers(root / "vendor/mbedtls/library"))
    if len(files) <= len(FIXED) or len(set(files)) != len(files):
        raise ValueError("Missing or duplicate helper build inputs")
    return sorted(files, key=lambda p: p.relative_to(root).as_posix())


def digest_inputs(root):
    digest = hashlib.sha256()
    for path in inputs(root):
        if path.is_symlink() or not path.is_file():
            raise ValueError("Missing or linked helper build input")
        name = path.relative_to(root).as_posix().encode("utf-8")
        data = path.read_bytes()
        digest.update(len(name).to_bytes(4, "big")); digest.update(name)
        digest.update(len(data).to_bytes(8, "big")); digest.update(data)
    return digest.hexdigest()


def verify(root):
    if digest_inputs(root) != EXPECTED_INPUTS:
        raise ValueError("Recovery helper source inputs changed; rebuild and review the helper")
    path = root / RESOURCE
    if path.is_symlink() or not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != EXPECTED_BINARY:
        raise ValueError("Bundled recovery helper differs from the reviewed binary")


def main():
    try:
        verify(ROOT)
    except (OSError, ValueError) as error:
        print("Recovery helper check failed:", error, file=sys.stderr)
        return 1
    print("Recovery helper source inputs and bundled binary match their reviewed pins.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
