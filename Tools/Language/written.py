"""Compile written-domain word associations from the verified topic corpus.

Requires build/v4/input/zh.txt from articles.py. Uses the existing KBT1
compiler with the same word segmentation as topics.kbs. Only
the final model leaves the temporary directory.
"""
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from articles import WORK, verify
from corpus import ROOT
from topics import ZH, compile_tool


def main():
    if sys.byteorder != 'little':
        raise SystemExit("Requires a little-endian host")
    articles = WORK / "zh.txt"
    verify(articles, ZH)
    with TemporaryDirectory(dir=WORK.parent) as tmp:
        stage = Path(tmp)
        segment, count, rank = [compile_tool(stage, name) for name in ("topics", "links", "linkrank")]
        words = [ROOT / "Data/pinyin.tsv", ROOT / "Data/Language/conversation.tsv"]
        counts = stage / "counts"
        with subprocess.Popen([segment, "--segment", articles, *words], stdout=subprocess.PIPE) as feed:
            with feed.stdout, counts.open("wb") as output:
                subprocess.run([count, "--adjacent-only", *words], cwd=stage, stdin=feed.stdout, stdout=output, check=True)
            if feed.wait():
                raise RuntimeError("Failed to segment written text")
        excluded = stage / "excluded"
        excluded.write_text(" ".join(str(ord(c)) for c in "艹肏屌妓嫖淫奸婊逼屎尿滚操杀死贱傻蠢癌"), encoding="ascii")
        result = stage / "written.kbt"
        subprocess.run([rank, counts, excluded, result], check=True)
        result.replace(ROOT / "Data/Language/written.kbt")


if __name__ == "__main__":
    main()
