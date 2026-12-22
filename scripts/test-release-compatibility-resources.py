#!/usr/bin/env python3
"""Packaging regression: the compatibility files must be present and exact."""
import importlib.util
import hashlib
import tempfile
from pathlib import Path

checker = Path(__file__).with_name("check-release-compatibility-resources.py")
spec = importlib.util.spec_from_file_location("compatibility_resources", checker)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

with tempfile.TemporaryDirectory(prefix="hakchi-release-resources-") as temporary:
    root = Path(temporary)
    source = root / "source"
    bundle = root / "App.app"
    destination = bundle / "Contents/Resources/SwiftHakchi_SwiftHakchi.bundle/Contents/Resources"
    for number, relative in enumerate(module.REQUIRED):
        for base in (source, destination):
            file = base / relative
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(f"synthetic-resource-{number}".encode())
    owner = "SNESCompatibilityDirectOwner/trial-menu-owner"
    module.PINNED_SHA256 = {name: hashlib.sha256((source / name).read_bytes()).hexdigest() for name in module.PINNED_SHA256}
    module.verify(bundle, source)
    for pinned in module.PINNED_SHA256:
        original = (source / pinned).read_bytes()
        (source / pinned).write_bytes(b"changed on both sides")
        (destination / pinned).write_bytes(b"changed on both sides")
        try:
            module.verify(bundle, source)
            raise AssertionError(f"A changed source and bundled helper were accepted: {pinned}")
        except module.ResourceError:
            pass
        (source / pinned).write_bytes(original)
        (destination / pinned).write_bytes(original)
    for relative in module.REQUIRED:
        file = destination / relative
        original = file.read_bytes()
        file.unlink()
        try:
            module.verify(bundle, source)
            raise AssertionError(f"Missing {relative} was accepted")
        except module.ResourceError:
            pass
        file.write_bytes(original + b"changed")
        try:
            module.verify(bundle, source)
            raise AssertionError(f"Changed {relative} was accepted")
        except module.ResourceError:
            pass
        file.unlink()
        file.symlink_to(source / relative)
        try:
            module.verify(bundle, source)
            raise AssertionError(f"Linked {relative} was accepted")
        except module.ResourceError:
            pass
        file.unlink()
        file.write_bytes(original)
    linked_directory = destination / "SNESCompatibilityFrontend"
    relocated = root / "relocated-frontend"
    linked_directory.rename(relocated)
    linked_directory.symlink_to(relocated, target_is_directory=True)
    try:
        module.verify(bundle, source)
        raise AssertionError("A linked resource directory was accepted")
    except module.ResourceError:
        pass
    linked_directory.unlink()
    relocated.rename(linked_directory)
    module.verify(bundle, source)
    resource_bundle = destination.parent.parent
    shadow = resource_bundle / owner
    shadow.parent.mkdir()
    shadow.write_bytes((source / owner).read_bytes())
    try:
        module.verify(bundle, source)
        raise AssertionError("Two layouts in one bundle were accepted")
    except module.ResourceError:
        pass
    shadow.unlink()
    shadow.parent.rmdir()
    for item in destination.iterdir():
        item.rename(resource_bundle / item.name)
    destination.rmdir()
    destination.parent.rmdir()
    module.verify(bundle, source)
    (resource_bundle / owner).unlink()
    try:
        module.verify(bundle, source)
        raise AssertionError("A missing helper in a flat bundle was accepted")
    except module.ResourceError:
        pass

print("Compatibility resource packaging checks passed.")
