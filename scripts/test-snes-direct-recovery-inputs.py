#!/usr/bin/env python3
"""Exercise the recovery helper source and resource drift checks locally."""
import importlib.util
import shutil
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
checker = Path(__file__).with_name("check-snes-direct-recovery-inputs.py")
spec = importlib.util.spec_from_file_location("direct_recovery_inputs", checker)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def must_refuse(root):
    try:
        module.verify(root)
    except (OSError, ValueError):
        return
    raise AssertionError("Changed helper source or resource was accepted")


with tempfile.TemporaryDirectory(prefix="hakchi-recovery-input-test-") as temp:
    root = Path(temp)
    for source in module.inputs(module.ROOT) + [module.ROOT / module.RESOURCE]:
        target = root / source.relative_to(module.ROOT)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
    module.verify(root)
    source = root / (module.OWNER + "direct-pending-command.c")
    original = source.read_bytes()
    source.write_bytes(original + b"\n/* changed */\n")
    must_refuse(root)
    source.write_bytes(original)
    added = root / "vendor/mbedtls/include/mbedtls/unreviewed-test.h"
    added.write_bytes(b"new header")
    must_refuse(root)
    added.unlink()
    shadow = root / (module.OWNER + "launch-request.h")
    assert not shadow.exists()
    shadow.write_bytes(b"unreviewed shadow header")
    must_refuse(root)
    shadow.unlink()
    nested = root / "tools/snes-compatibility-launch/mbedtls/sha256.h"
    nested.parent.mkdir(parents=True, exist_ok=True)
    nested.write_bytes(b"unreviewed nested shadow header")
    must_refuse(root)
    nested.unlink()
    nested.parent.rmdir()
    nested.parent.symlink_to(root / "vendor/mbedtls/include/mbedtls", target_is_directory=True)
    must_refuse(root)
    nested.parent.unlink()
    binary = root / module.RESOURCE
    binary.write_bytes(binary.read_bytes() + b"changed")
    must_refuse(root)

print("Recovery helper drift checks passed.")
