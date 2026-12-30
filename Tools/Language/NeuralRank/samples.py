"""Produce a deterministic disjoint split from the local training corpora."""
import gzip
import hashlib
import json
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from articles import verify
from corpus import SOURCES, WORK
from InitialsRanker.train import segment, vocabulary
from topics import WORK as ARTICLES, ZH


def written(words):
    for name in ('cn.txt', 'sentence-collector.txt', 'wiki.zh-cn.txt'):
        path = WORK / 'source' / name
        verify(path, SOURCES[name][1])
        with path.open(encoding='utf-8') as stream:
            for line in stream:
                yield 0, line, (item for text in re.findall('[一-鿿]{4,}', line) for item in segment(text, words))
    path = ARTICLES / 'zh.txt'
    verify(path, ZH)
    with path.open(encoding='utf-8') as stream:
        for line in stream:
            text = line.strip()
            if 6 <= len(text) <= 64:
                yield 1, line, segment(text, words)


def dialogue(words):
    path = WORK / 'source/lccc_base_train.jsonl.gz'
    verify(path, SOURCES[path.name][1])
    with gzip.open(path, 'rt', encoding='utf-8') as stream:
        for line in stream:
            rows = []
            for span in json.loads(line):
                context = ''
                for word in span.split():
                    if len(context) >= 2 and 2 <= len(word) <= 4 and word in words:
                        rows.append((context, words[word][1], word))
                    context = (context + word)[-12:] if re.fullmatch('[一-鿿]+', word) else ''
            yield 2, line, rows


def emit(path):
    words = vocabulary()
    # Group whole conversations and text spans in the split. Remove repeated
    # positions across all three sources before dumping either partition.
    seen = set()
    counts = [0] * 3
    for kind, source in enumerate((written, dialogue)):
        with (path / f'positions-{kind}.tsv').open('w', encoding='utf-8') as stream:
            for domain, line, rows in source(words):
                valid = int(hashlib.sha256(line.strip().encode()).hexdigest()[:8], 16) % 10 == 0
                for row in rows:
                    if row in seen:
                        continue
                    seen.add(row)
                    counts[domain] += 1
                    print(domain, int(valid), *row, sep='\t', file=stream)
                if counts[domain] >= 1_000_000:
                    break
    print('Positions', counts, flush=True)


if __name__ == '__main__':
    emit(Path(sys.argv[1]))
