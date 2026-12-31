"""Repack the shipped language tables from archived counts, one at a time.

Run Tools/Offline/run.sh python3 -B Tools/Offline/tables_check.py after
restoring OfflineData/files. Requires clang++ and a little-endian host.
"""
import filecmp
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
FILES = ROOT / "OfflineData/files/build"


def adjacent_counts(source: Path, target: Path) -> None:
    """Keep the same two- and three-character suffixes as links.cpp --adjacent-only."""
    # The archived run predates that flag and also contains one-character,
    # topic and skip keys. Counts are independent per key in the KLC1 format.
    with source.open("rb") as src, target.open("wb") as dst:
        header = src.read(4 + (0xA000 - 0x4E00))
        if len(header) != 4 + (0xA000 - 0x4E00) or not header.startswith(b"KLC1"):
            raise ValueError(f"Invalid KLC1 input: {source}")
        dst.write(header)
        while row := src.read(16):
            key, _, size = struct.unpack("<QII", row)
            if not 1 <= size <= 64:
                raise ValueError(f"Invalid KLC1 row in {source}")
            items = src.read(16 * size)
            if len(items) != 16 * size:
                raise ValueError(f"Truncated KLC1 row in {source}")
            if (1 << 16) <= key < (1 << 48):
                dst.write(row)
                dst.write(items)


def check(stage: Path) -> None:
    tools = stage / "Tools/Language"
    data = stage / "Data/Language"
    data.mkdir(parents=True)
    shutil.copytree(ROOT / "Tools/Language", tools)
    (stage / "Tools/Lexicon").mkdir()
    for path in ("Tools/Lexicon/collocations.py", "Data/pinyin.tsv", "Data/Language/initials.tsv"):
        shutil.copyfile(ROOT / path, stage / path)
    for relative in ("association/counts.bin", "association/follow.bin", "association/links.bin",
                     "v4/topics.bin", "v5/weights", "v7/written/counts", "v7/written/excluded"):
        local = stage / "build" / relative
        local.parent.mkdir(parents=True, exist_ok=True)
        source = FILES / relative
        if not source.is_file():
            raise SystemExit(f"Missing archived input: {source}")
        local.symlink_to(source)

    env = dict(os.environ, KEYBOARD_OFFLINE="1", TMPDIR=str(stage))

    def run(*command):
        subprocess.run(command, check=True, cwd=stage, env=env)

    def compare(name):
        if not filecmp.cmp(data / name, ROOT / "Data/Language" / name, shallow=False):
            raise SystemExit(f"Rebuilt output differs from {name}")
        print("OK", name, flush=True)

    for script, flags, outputs in (
        ("conversation.py", (), ("conversation.tsv", "spoken.tsv")),
        ("build.py", (), ("contexts.kbl",)),
        ("continuations.py", ("--reuse",), ("next.kbw",)),
        ("continuations.py", ("--reuse", "--links"), ("links.kbt",)),
        ("topics.py", ("--reuse",), ("topics.kbs",)),
        ("initials.py", ("--reuse",), ("initials.kbr",)),
    ):
        run(sys.executable, "-B", tools / script, *flags)
        for output in outputs:
            compare(output)

    written = stage / "build/v7/written"
    run("clang++", "-O3", "-std=c++17", tools / "linkrank.cpp", "-o", stage / "linkrank")
    adjacent_counts(written / "counts", stage / "adjacent")
    run(stage / "linkrank", stage / "adjacent", written / "excluded", data / "written.kbt")
    compare("written.kbt")


if __name__ == "__main__":
    with TemporaryDirectory() as temporary:
        check(Path(temporary))
