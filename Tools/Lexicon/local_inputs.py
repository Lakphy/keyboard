"""Select the pinned lexicon inputs without writing into the offline archive."""
import argparse
import os
from pathlib import Path
from typing import Optional

ROOT = Path(__file__).resolve().parents[2]
ARCHIVE = ROOT / "OfflineData/files"


def local_path(relative: str) -> Path:
    archived = ARCHIVE / relative
    return archived if archived.exists() else ROOT / relative


def source_directory(description: str, relative: str) -> Optional[Path]:
    """An explicit directory takes precedence. None retains the online fallback."""
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument("directory", type=Path, nargs="?", help="Directory of pinned source files")
    parser.add_argument("--offline", action="store_true", help="Require local inputs, never download")
    args = parser.parse_args()
    if args.directory is not None:
        return args.directory
    directory = local_path(relative)
    if directory.is_dir():
        return directory
    if args.offline or os.environ.get("KEYBOARD_OFFLINE") == "1":
        parser.error(f"Offline data unavailable. Restore {ARCHIVE / relative} or specify a source directory.")
    return None
