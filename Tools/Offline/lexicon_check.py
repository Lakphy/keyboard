"""Rebuild and compare six artifacts offline without touching the working tree.

Use Python 3.9+, pyarrow 20 and clang++. Restore the archive first. The
initials table also needs the pinned training counts and article stream from
Tools/Language/corpus.py and articles.py, either archived or under build/.
"""
import os
from pathlib import Path
from shutil import copy2
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
STEPS = (
    ("Lexicon/build.py", "Data/pinyin.tsv"),
    ("Lexicon/characters.py", "Data/characters.tsv"),
    ("Lexicon/strokes.py", "Data/strokes.tsv"),
    ("Lexicon/emoji.py", "Data/Emoji/unicode.tsv"),
    ("Emoji/train.py", "Sources/KeyboardPinyin/Resources/emoji.kbi"),
    ("Lexicon/initials.py", "Data/Language/initials.tsv"),
)


def check(stage: Path) -> None:
    inputs = [
        *ROOT.glob("Tools/Lexicon/*.py"),
        *ROOT.glob("Tools/Lexicon/*.tsv"),
        ROOT / "Tools/Lexicon/contemporary.txt",
        ROOT / "Tools/Emoji/train.py",
        ROOT / "Tools/Language/count.cpp",
        ROOT / "Data/Language/conversation.tsv",
        ROOT / "Data/Emoji/modern.tsv",
    ]
    for path in inputs:
        target = stage / path.relative_to(ROOT)
        target.parent.mkdir(parents=True, exist_ok=True)
        copy2(path, target)
    (stage / "OfflineData").symlink_to(ROOT / "OfflineData", target_is_directory=True)
    for relative in ("build/association/counts.bin", "build/v4/input/zh.txt", "build/v4/input/ts.txt"):
        if not (ROOT / "OfflineData/files" / relative).is_file():
            dest = stage / relative
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.symlink_to((ROOT / relative).resolve(strict=True))
    env = dict(os.environ, KEYBOARD_OFFLINE="1")
    for script, output in STEPS:
        subprocess.run([sys.executable, "-B", stage / "Tools" / script], env=env, check=True)
        if (stage / output).read_bytes() != (ROOT / output).read_bytes():
            raise SystemExit(f"Rebuilt output differs from {output}")
        print(f"OK {output}", flush=True)


if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        check(Path(directory))
