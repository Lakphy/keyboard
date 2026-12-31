"""Bind the final signed LocalQwen code to the input method's Info.plist."""

import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
KEY = "KeyboardQwenManifestSHA256"
LIBRARIES = {f"lib{name}.0.dylib" for name in (
    "llama", "ggml", "ggml-base", "ggml-blas", "ggml-cpu", "ggml-metal", "ggml-rpc"
)}
MODEL = "1c728e4fe4abb28cde33b59cd66396e62b2ef755f53db44cdb54e9655b863782"
LICENSE = "94f29bbed6a22c35b992c5c6ebf0e7c92f13b836b90f36f461c9cf2f0f1d010d"


def digest(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Expected a regular file at {path}")
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            sha.update(block)
    return sha.hexdigest()


def bundle(app, seal):
    contents = app / "Contents"
    resources = contents / "Resources/LocalQwen"
    frameworks = contents / "Frameworks"
    helpers = contents / "Helpers"
    for directory in (contents, resources.parent, resources, frameworks, helpers):
        if directory.is_symlink() or not directory.is_dir():
            raise ValueError(f"Expected a directory at {directory}")
    if {path.name for path in frameworks.iterdir()} != LIBRARIES:
        raise ValueError("Unexpected LocalQwen library set")
    if digest(resources / "model.gguf") != MODEL or digest(resources / "llama-LICENSE") != LICENSE:
        raise ValueError("Unexpected LocalQwen model or license")

    hashes = {name: digest(frameworks / name) for name in LIBRARIES}
    hashes["score"] = digest(helpers / "score")
    data = (json.dumps(hashes, sort_keys=True, indent=2) + "\n").encode()
    manifest = resources / "manifest.json"
    info = contents / "Info.plist"
    if manifest.is_symlink() or info.is_symlink():
        raise ValueError("Refusing symlink in LocalQwen metadata")
    metadata = plistlib.loads(info.read_bytes())
    previous = metadata.pop(KEY, None)
    if metadata != plistlib.loads((ROOT / "Packaging/Info.plist").read_bytes()):
        raise ValueError("Stale input method metadata. Rebuild after changing Info.plist")
    fingerprint = hashlib.sha256(data).hexdigest()
    if seal:
        manifest.write_bytes(data)
        metadata[KEY] = fingerprint
        info.write_bytes(plistlib.dumps(metadata, sort_keys=False))
    elif previous != fingerprint or manifest.read_bytes() != data:
        raise ValueError("Stale LocalQwen manifest or signature")


def smoke_test(app):
    # Check after signing too. Valid signatures alone cannot tell whether
    # dyld will load all bundled libraries under the hardened runtime.
    run = subprocess.run([app.resolve() / "Contents/MacOS/keyboard", "--check-qwen"],
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         encoding="utf-8", timeout=100)
    print(run.stdout, end="")
    if run.returncode or "关闭千问后已停止增强" not in run.stdout:
        raise ValueError("The installed input method failed its LocalQwen check")


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("seal", "verify", "check"):
        sys.exit("usage: qwen_bundle.py seal|verify|check IME_APP")
    try:
        app = Path(sys.argv[2])
        bundle(app, sys.argv[1] == "seal")
        if sys.argv[1] == "check":
            smoke_test(app)
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.SubprocessError) as error:
        sys.exit(f"LocalQwen: {error}")
