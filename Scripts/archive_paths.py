"""Search the raw bytes too. Mach-O debug paths can be invisible to strings."""

import mmap
from pathlib import Path
import sys

from qwen_bundle import LIBRARIES, ROOT


FORBIDDEN = (b"/Users/", b"/private/var/folders/", str(ROOT).encode() + b"/")
UPSTREAM = b"/Users/runner/work/llama.cpp/llama.cpp/"


def verify_paths(app, guide):
    frameworks = app / "Contents/Helpers/keyboard.app/Contents/Frameworks"
    for path in [guide, *app.rglob("*")]:
        if path.is_dir() or path.stat().st_size == 0:
            continue
        with path.open("rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as data:
            # Only upstream llama.cpp binaries contain these __FILE__ constants.
            # Keep rejecting any other local path even in the same library.
            payload = (data[:].replace(UPSTREAM, b"") if path.parent == frameworks
                       and path.name in LIBRARIES else data)
            if any(payload.find(prefix) != -1 for prefix in FORBIDDEN):
                raise ValueError(f"Local build path in {path}. Strip debug information before signing.")


if __name__ == "__main__":
    try:
        verify_paths(*map(Path, sys.argv[1:]))
    except (OSError, ValueError) as error:
        sys.exit(f"archive: {error}")
