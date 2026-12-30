"""KBA1. Syntax and written-vs-spoken priors for a calibrated initials shortlist."""
import argparse
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile

import numpy as np
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from articles import verify
from corpus import ROOT, WORK as CHAT, SOURCES
from topics import WORK as WIKI, ZH

# Pinned upstream Jieba dictionary, already credited in THIRD_PARTY_NOTICES.
JIEBA = '7197c3211ddd98962b036cdf40324d1ea2bfaa12bd028e68faa70111a88e12a8'
CHAT_COUNTS = '899f16e88d3f32d2396d4aa0f750f3e2b40d26374dfc6dd49b9768c1648ffbbb'
WIKI_COUNTS = 'fd6fd9c59e153b99989b38ac8d8df66f137fd6c9000b6cb6ea1d187781215a33'
TAGS = 'n nr v i l ns m nz nrt zg nt a vn z d t j b g r s c nrfg x f ng o q vg p ad mq'.split()


def vocabulary(path):
    verify(path, JIEBA)
    result = {}
    for line in path.read_text(encoding='utf8').splitlines():
        word, freq, tag = line.split()
        if tag in TAGS and re.fullmatch('[一-鿿]{2,4}', word):
            result[int.from_bytes(word.encode('utf-16be'), 'big')] = (TAGS.index(tag), int(freq))
    return result


def prepare(stage, vocab):
    wiki = WIKI / 'zh.txt'
    chat = CHAT / 'source/lccc_base_train.jsonl.gz'
    verify(wiki, ZH)
    verify(chat, SOURCES[chat.name][1])
    for target, src in [('count', HERE.parent / 'count.cpp'), ('topics', HERE.parent / 'topics.cpp'),
                        ('tally', HERE / 'count.cpp')]:
        subprocess.run(['clang++', '-O3', '-std=c++17', src, '-o', stage / target], check=True)
    with (stage / 'tags').open('w', encoding='ascii') as output:
        for key, (tag, _) in vocab.items():
            print(key, tag, file=output)
    with wiki.open('rb') as stream, (stage / 'wiki.bin').open('wb') as out:
        subprocess.run([stage / 'count'], cwd=stage, stdin=stream, stdout=out, check=True)
    for name, cmd in [('chat', ['gzip', '-dc', chat]),
                      ('wiki', [stage / 'topics', '--segment', wiki, ROOT / 'Data/pinyin.tsv',
                                ROOT / 'Data/Language/conversation.tsv'])]:
        with subprocess.Popen(cmd, stdout=subprocess.PIPE) as source, (stage / (name + '.tags')).open('wb') as out:
            subprocess.run([stage / 'tally', stage / 'tags'], stdin=source.stdout, stdout=out, check=True)
            if source.wait():
                raise RuntimeError('Invalid training stream')


def histogram(path, expected):
    verify(path, expected)
    rows = np.fromfile(path, dtype='<u8,<u4')
    key, count = rows['f0'], rows['f1']
    counts = np.zeros(65536)
    short = key < 65536
    counts[key[short]] = count[short]
    return counts, rows


def lookup(keys, values, items):
    pos = np.searchsorted(keys, items)
    pos[pos == len(keys)] = 0
    return np.where((keys[pos] == items).reshape(items.shape + (1,) * (values.ndim - 1)), values[pos], 0)


def part_of_speech(stage):
    # Pool the two corpora to keep the rare classes well-conditioned.
    src = []
    for name in ('wiki', 'chat'):
        rows = np.fromfile(stage / (name + '.tags'), dtype='<u4,32<u4')
        src.append(np.sort(rows, order='f0'))
    keys = np.union1d(src[0]['f0'], src[1]['f0'])
    counts = sum(lookup(r['f0'], r['f1'], keys) for r in src).astype('f8')
    keep = (keys < 65536) | (counts.sum(axis=1) >= 40)
    keys, counts = keys[keep], counts[keep]
    assert keys[0] == 0 and len(keys) > 1000
    base = counts[0] + 1
    base /= base.sum()
    n = np.searchsorted(keys, 65536)
    unigram = counts[:n]
    smoothed = (unigram + 300 * base) / (unigram.sum(1, keepdims=True) + 300)
    suffix = lookup(keys[:n], smoothed, keys[n:] & 65535)
    bigram = (counts[n:] + 80 * suffix) / (counts[n:].sum(1, keepdims=True) + 80)
    values = np.log(np.concatenate([smoothed, bigram]) / base)
    return keys[1:], np.clip(np.rint(values[1:] * 24), -127, 127).astype('i1')


def phrases(single, rows):
    keys, counts = rows['f0'], rows['f1']
    # Keep only Hanzi sequences, excluding the boundary sentinels.
    keep = ((keys & 65535) >= 0x4e00) & (counts >= 3)
    for shift in (16, 32, 48):
        keep &= ((keys >> shift) & 65535) != 0x3000
    two = keep & (keys >= 65536) & (keys < 2**32)
    idx = np.argsort(keys[two])
    vocabulary, freq = keys[two][idx], counts[two][idx]
    # For a fixed prefix, normalize by the candidate's own frequency and
    # omit the history-only denominator. Store a single increment at each
    # backoff level. A fourgram includes its shorter trigram contribution.
    total = single[0x4e00:0xa000].sum()
    at = keep & (keys >= 2**32) & (counts >= 12)
    grams, hits = keys[at], counts[at]
    order = np.argsort(grams)
    grams, hits = grams[order], hits[order]
    n = np.searchsorted(grams, 2**48)
    prob = (lookup(vocabulary, freq, grams & 0xffffffff) + 5.) / total
    x = hits / (20000 * prob)
    parent = lookup(grams[:n], x[:n], grams[n:] & 0xffffffffffff)
    x[n:] = parent + 8 * x[n:] * (1 + single[(grams[n:] >> 32) & 65535] / 20000)
    values = np.clip(np.rint(24 * np.log1p(x)), 0, 255).astype('u1')
    keep = values >= 10
    return grams[keep], values[keep]


def table(keys, values, shift):
    bins = (keys.astype('<u8') * np.uint64(0x9e3779b97f4a7c15)) >> np.uint64(64-shift)
    offsets = np.bincount(bins.astype('i4'), minlength=1 << shift)
    assert max(offsets) <= 64
    index = np.argsort(bins, kind='stable')
    return (np.r_[0, np.cumsum(offsets)].astype('<u4').tobytes() +
            keys[index].tobytes() + values[index].tobytes())


def pack(stage, vocab, out):
    chat, _ = histogram(CHAT / 'counts.bin', CHAT_COUNTS)
    wiki, rows = histogram(stage / 'wiki.bin', WIKI_COUNTS)
    tags, syntax = part_of_speech(stage)
    keys = np.asarray(list(vocab), dtype='<u8')
    classes, frequency = np.asarray(list(vocab.values())).T
    freq = np.maximum(4, np.log1p(frequency))
    terms = ((np.clip(np.rint(freq * 128), 0, 2047).astype('i4') << 5) | classes).astype('<u2')
    ratio = chat[0x4e00:0xa000].sum() / wiki[0x4e00:0xa000].sum()
    style = np.clip(np.log((wiki + 10) / (chat + 10) * ratio), -1.5, 1.5)
    style = np.where(wiki + chat > 0, np.rint(style * 64), 0).astype('i1')
    grams, scores = phrases(wiki, rows)
    with out.open('wb') as data:
        data.write(struct.pack('<4sIII', b'KBA1', len(keys), len(tags), len(grams)))
        data.write(style.tobytes())
        data.write(table(keys, terms, 17))
        data.write(table(tags, syntax, 15))
        data.write(table(grams, scores, 19))
    print('terms', len(keys), 'syntax rows', len(tags), 'boundary scores', len(grams), 'bytes', out.stat().st_size)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('jieba', type=Path)
    parser.add_argument('--output', type=Path, default=ROOT / 'build/domains.kba')
    args = parser.parse_args()
    words = vocabulary(args.jieba)
    with tempfile.TemporaryDirectory(dir=ROOT / 'build') as work:
        prepare(Path(work), words)
        pack(Path(work), words, args.output)
