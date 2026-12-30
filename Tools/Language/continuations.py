"""Compile one of the optional prediction tables from the verified training files."""
import argparse
import subprocess
import sys
from tempfile import TemporaryDirectory
from pathlib import Path
from corpus import ROOT, WORK, collect

HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--links', action='store_true', help='Build the whole-word and skip-context table')
    parser.add_argument('--source', type=Path, default=WORK / 'source')
    parser.add_argument('--reuse', action='store_true', help='Reuse locally computed split counts after ranking changes')
    args = parser.parse_args()
    if sys.byteorder != 'little':
        raise SystemExit('Requires a little-endian host')
    WORK.mkdir(parents=True, exist_ok=True)
    counts = WORK / ('links.bin' if args.links else 'follow.bin')
    counter = 'links.cpp' if args.links else 'follow.cpp'
    compiler = 'linkrank.cpp' if args.links else 'rank.cpp'
    if not args.reuse:
        args.source.mkdir(parents=True, exist_ok=True)
        collect(args.source, counter, [ROOT / 'Data/pinyin.tsv', ROOT / 'Data/Language/conversation.tsv'], counts)
    output = ROOT / 'Data/Language' / ('links.kbt' if args.links else 'next.kbw')
    with TemporaryDirectory(dir=WORK) as tmp:
        directory = Path(tmp)
        blocked = directory / 'excluded'
        blocked.write_text(' '.join(str(ord(c)) for c in '艹肏屌妓嫖淫奸婊逼屎尿滚操杀死贱傻蠢癌'), encoding='ascii')
        binary = directory / 'rank'
        subprocess.run(['clang++', '-O3', '-std=c++17', HERE / compiler, '-o', binary], check=True)
        subprocess.run([binary, counts, blocked, directory / output.name], check=True)
        (directory / output.name).replace(output)


if __name__ == '__main__':
    main()
