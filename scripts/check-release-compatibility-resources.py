#!/usr/bin/env python3
"""Verify that the packaged compatibility resources match the project files.

This checks packaging only. It does not establish that compatibility sync,
console gameplay, or save recovery are implemented or safe to use.
"""
import hashlib
import sys
from pathlib import Path

REQUIRED = (
    "SNESCompatibilityFrontend/retroarch",
    "SNESCompatibilityCore/core.so",
    "SNESCompatibilityProbe/size-probe",
    "SNESCompatibilityDirectOwner/trial-menu-owner",
    "SNESCompatibilityDirectOwner/descriptor-trial-owner",
    "SNESCompatibilityDirectOwner/direct-recovery",
    "SNESCompatibilityDirectOwner/direct-player",
    "SNESCompatibilityDirectOwner/direct-player-v18",
    "SNESCompatibilityDirectOwner/module-files.sha256",
    "SNESCompatibilityDirectOwner/sram-observer",
    "SNESCompatibilityDirectOwner/MUSL-COPYRIGHT.txt",
    "SNESCompatibilityDirectOwner/ZIG-LICENSE.txt",
    "SNESCompatibilityController.cfg",
)
PINNED_SHA256 = {
    "SNESCompatibilityDirectOwner/descriptor-trial-owner": "d45f6a605983fb03d222435083e657607fccfa1fb5f37ae2aa3a6b414561570d",
    "SNESCompatibilityDirectOwner/sram-observer": "8882bbe7e26567e5a2dfe85c870ed10130467f828aafea7f2192569a92e28f34",
    "SNESCompatibilityDirectOwner/trial-menu-owner": "ee131b2e5ab594cdd750b03109f4a6cb5dd220b0c976d70603c5a356e658fb66",
    "SNESCompatibilityDirectOwner/module-files.sha256": "9f5bd035da0eb4837a54b8b12e46ff0512608dbe1361f598e27ccc2f3a0c2c75",
    "SNESCompatibilityDirectOwner/direct-player-v18": "d38e15bc25c13da932362506aadf2bb47b996ba9a33e2d3bcb9dc70de06986e9",
    "SNESCompatibilityDirectOwner/direct-player": "d23f3a7b223ce435062ecaae09c15324ca8e047af93914ece43aa41dba3c661c",
    "SNESCompatibilityDirectOwner/direct-recovery": "767b0921934f245b3dcfa11ec79ee7811699a3f8974daf8acaff0cf17615b3f9",
}


class ResourceError(Exception):
    pass


def _regular_file(root: Path, relative: str) -> Path:
    if root.is_symlink() or not root.is_dir():
        raise ResourceError("Resource directory is missing or linked")
    path = root
    for part in Path(relative).parts:
        path = path / part
        if path.is_symlink():
            raise ResourceError("A resource path contains a link")
    if not path.is_file():
        raise ResourceError(f"Missing required resource: {relative}")
    return path


def verify(bundle: Path, source: Path) -> None:
    destination = "Contents/Resources/SwiftHakchi_SwiftHakchi.bundle/"
    # SwiftPM's native builder emits a flat bundle. The Xcode builder emits
    # a macOS Contents/Resources bundle. Validate one layout for every file.
    contents = bundle / destination / "Contents"
    if contents.exists() or contents.is_symlink():
        if any((bundle / destination / item).exists() or (bundle / destination / item).is_symlink()
               for item in REQUIRED):
            raise ResourceError("The resource bundle mixes flat and nested resources")
        destination += "Contents/Resources/"
    try:
        for relative in REQUIRED:
            expected = _regular_file(source, relative).read_bytes()
            actual = _regular_file(bundle, destination + relative).read_bytes()
            if not expected or actual != expected:
                raise ResourceError(f"Packaged compatibility resource differs: {relative}")
            if relative in PINNED_SHA256 and hashlib.sha256(actual).hexdigest() != PINNED_SHA256[relative]:
                raise ResourceError(f"Packaged compatibility resource is not the verified build: {relative}")
    except OSError as error:
        raise ResourceError("Could not read a required compatibility resource") from error


def main() -> int:
    if len(sys.argv) != 2:
        print("Usage: check-release-compatibility-resources.py /path/to/app", file=sys.stderr)
        return 2
    source = Path(__file__).resolve().parent.parent / "SwiftHakchi/Resources"
    try:
        verify(Path(sys.argv[1]), source)
    except ResourceError as error:
        print(f"Compatibility resource check failed: {error}", file=sys.stderr)
        return 1
    print("Compatibility resources are present and match the project files.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
