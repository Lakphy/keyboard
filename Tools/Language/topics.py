"""Compile the optional KBS1 whole-word association table on little-endian hosts."""
import argparse
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from articles import WORK, verify
from corpus import ROOT, WORK as TRAINING, fetch

HERE = Path(__file__).resolve().parent
ZH = 'f1e667b167fca92370ffde7d3c2a03830b32413bba1ebcec20d7ad5cf718b7f0'


def compile_tool(stage, source):
    executable = stage / source
    subprocess.run(['clang++', '-O3', '-std=c++17', HERE / (source + '.cpp'), '-o', executable], check=True)
    return executable


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reuse', action='store_true', help='Reuse existing pair counts after scoring changes')
    args = parser.parse_args()
    if sys.byteorder != 'little':
        raise SystemExit('Requires a little-endian host')
    WORK.mkdir(parents=True, exist_ok=True)
    counts = WORK.parent / 'topics.bin'
    with TemporaryDirectory(dir=WORK.parent) as tmp:
        stage = Path(tmp)
        if not args.reuse:
            source = TRAINING / 'source'
            source.mkdir(parents=True, exist_ok=True)
            chat = fetch(source, 'lccc_base_train.jsonl.gz')
            articles = WORK / 'zh.txt'
            verify(articles, ZH)
            counter = compile_tool(stage, 'topics')
            inputs = [articles, ROOT / 'Data/pinyin.tsv', ROOT / 'Data/Language/conversation.tsv']
            with (stage / 'data').open('wb') as output, subprocess.Popen(
                ['gzip', '-dc', chat], stdout=subprocess.PIPE
            ) as feed:
                subprocess.run([counter, *inputs], cwd=stage, stdin=feed.stdout, stdout=output, check=True)
                if feed.wait():
                    raise RuntimeError('Training stream ended prematurely')
            (stage / 'data').replace(counts)
        excluded = stage / 'excluded'
        excluded.write_text(' '.join(str(ord(c)) for c in '艹肏屌妓嫖淫奸婊逼屎尿滚操杀死贱傻蠢癌'), encoding='ascii')
        scorer = compile_tool(stage, 'topicrank')
        dest = stage / 'topics.kbs'
        subprocess.run([scorer, counts, excluded, dest], check=True)
        dest.replace(ROOT / 'Data/Language/topics.kbs')


if __name__ == '__main__':
    main()
