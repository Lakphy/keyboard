"""Paired release timings. Supply old and new folders containing the CLI and tables."""
import argparse
from pathlib import Path
import random
import re
import statistics
import subprocess
import time

ROOT = Path(__file__).resolve().parents[2]
HISTORY = ('我们下周去', '我正在用', '我要给你发', '这个项目需要重新', '了解一下', '你觉得',
           '今天中午吃', '我刚收到', '在北京工作', '接下来需要', '我想买', '不是这个意思')


def benchmark(old, new):
    tools = (old, new)
    rng = random.Random(53793)
    codes = {2: [], 3: [], 4: []}
    full = []
    for line in (ROOT / 'Data/pinyin.tsv').read_text(encoding='utf-8').splitlines():
        if line.startswith('#'):
            continue
        spelling, text, _ = line.split('\t')
        full.append(spelling.replace(' ', ''))
        if len(text) not in codes or not all('一' <= c <= '鿿' for c in text):
            continue
        syllables = spelling.split()
        if len(syllables) == len(text):
            codes[len(text)].append(''.join(s[0] for s in syllables))

    def query(folder, batch):
        return subprocess.check_output([folder / 'keyboard-tool', 'associate', folder / 'pinyin.kbd',
                                        folder / 'contexts.kbl'], input=batch)

    def check(label, batch):
        a, b = [query(folder, batch).splitlines() for folder in tools]
        assert len(a) == len(b) == batch.count(b'\n')
        print(label, 'identical rows', sum(x == y for x, y in zip(a, b)), '/', len(a), flush=True)

    cases = {k: rng.sample(v, 3200) for k, v in codes.items()}
    unique = sorted({code for group in cases.values() for code in group})
    check('no-context', ''.join(f'-\t{code}\n' for code in unique).encode())
    check('full', ''.join(f'今天\t{code}\n' for code in rng.sample(full, 3000)).encode())
    for kind in ['bench', 'bench-context', 'bench-next', 'bench-personal', 2, 3, 4]:
        results = [[], []]
        if isinstance(kind, int):
            batch = ''.join(f'{HISTORY[i % len(HISTORY)]}\t{k}\n'
                            for i, k in enumerate(cases[kind])).encode()
        for i in range(8):
            for j in ((0, 1) if i % 2 == 0 else (1, 0)):
                folder = tools[j]
                if isinstance(kind, int):
                    start = time.perf_counter_ns()
                    query(folder, batch)
                    values = [(time.perf_counter_ns() - start) / 1000 / len(cases[kind])]
                else:
                    raw = subprocess.check_output([folder / 'keyboard-tool', kind, folder / 'pinyin.kbd'], text=True)
                    values = [1000*float(v) for v in re.findall(r'P(?:50|95|99) ([0-9.]+) ms', raw)]
                    assert len(values) == 3, raw
                if i:
                    results[j].append(values)
        print(kind, [[round(statistics.median(v), 2) for v in zip(*group)] for group in results], flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('old', type=Path)
    parser.add_argument('new', type=Path)
    args = parser.parse_args()
    benchmark(args.old, args.new)
