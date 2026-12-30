"""Train and quantize the KBR1 contextual initials ranker. Offline only."""
import argparse
from collections import defaultdict
from math import log1p
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory

from articles import WORK as WIKI, verify
from corpus import ROOT, WORK as TRAINING, fetch
from topics import compile_tool, ZH

WORK = ROOT / 'build/v5'
LANG = ROOT / 'Data/Language'
DICTIONARIES = (ROOT / 'Data/pinyin.tsv', LANG / 'conversation.tsv')
WIDTH = 96
STRIDE = WIDTH + 16
ROW = struct.Struct(f'<QII{WIDTH}f')


def entries(files):
    for source in files:
        for line in source.read_text(encoding='utf-8').splitlines():
            if line.startswith('#') or not line:
                continue
            pinyin, term, freq = line.split('\t')
            parts = pinyin.split()
            if not (1 <= len(term) <= 4 and len(parts) == len(term) and all('一' <= c <= '鿿' for c in term)):
                continue
            key = int.from_bytes(term.encode('utf-16be'), 'big')
            yield key, ''.join(p[0] for p in parts), int(freq)


def fit(stage):
    (TRAINING / 'source').mkdir(parents=True, exist_ok=True)
    chat = fetch(TRAINING / 'source', 'lccc_base_train.jsonl.gz')
    articles = WIKI / 'zh.txt'
    verify(articles, ZH)
    counter = compile_tool(stage, 'topics')
    with (stage / 'samples').open('wb') as out, subprocess.Popen(
            ['gzip', '-dc', chat], stdout=subprocess.PIPE) as feed:
        subprocess.run([counter, '--samples', articles, *DICTIONARIES], stdin=feed.stdout, stdout=out, check=True)
        if feed.wait():
            raise RuntimeError('Truncated training data')
    terms, groups = {}, {}
    for k, code, _ in entries(DICTIONARIES):
        terms.setdefault(k, code)
    with (stage / 'defs').open('w', encoding='ascii') as out:
        for k, code in terms.items():
            print(k, groups.setdefault(code, len(groups)+1), file=out)
    trainer = stage / 'train'
    subprocess.run(['clang++', '-O3', '-ffast-math', '-std=c++17',
                    Path(__file__).with_suffix('.cpp'), '-o', trainer], check=True)
    subprocess.run([trainer, stage / 'defs', stage / 'samples', stage / 'weights', '5'], check=True)
    (stage / 'weights').replace(WORK / 'weights')


def quantize(values):
    scale = max(map(abs, values)) / 127
    if not 0 < scale < 1:
        raise ValueError('Non-finite or unstable weights')
    return struct.pack(f'<f{WIDTH}b', scale, *(round(v / scale) for v in values))


def pack(dest):
    targets, records, buckets = {}, {}, defaultdict(dict)
    for word, field, n, *values in ROW.iter_unpack((WORK / 'weights').read_bytes()):
        if field == 0:
            targets[word] = (n, quantize(values) if n >= 3 else bytes(WIDTH+4))
        elif n >= 20:
            records[field << 48 | word] = struct.pack('<QHH', word, 0, 0) + quantize(values)
    for word, code, frequency in entries((*DICTIONARIES, LANG / 'initials.tsv')):
        if len(code) < 2:
            continue
        group = buckets[code]
        group[word] = max(frequency, group.get(word, 0))
    # Do not infer missing pronunciations from a single character. Each
    # candidate is taken from an actual whole-word reading.
    for code, terms in buckets.items():
        key = 4 << 48 | int.from_bytes(code.encode('ascii'), 'big')
        data = bytearray()
        for word, frequency in terms.items():
            count, vector = targets.get(word, (0, bytes(WIDTH+4)))
            data += struct.pack('<QHH', word, round(1024*log1p(frequency)), round(1024*log1p(count)))
            data += vector
        records[key] = data
    # Keep the no-key path bounded and independent of phonetic group sizes.
    blocked = set(map(ord, '艹肏屌妓嫖淫奸婊逼屎尿滚操杀死贱傻蠢癌'))
    frequent = sorted(targets, key=lambda k: -targets[k][0])
    data = bytearray()
    for word in frequent:
        if any((word >> j) & 65535 in blocked for j in (0, 16, 32, 48)):
            continue
        count, vector = targets[word]
        data += struct.pack('<QHH', word, 0, round(1024*log1p(count))) + vector
        if len(data) == 4096 * STRIDE:
            break
    records[7 << 48] = data[:128 * STRIDE]
    tail = data[128 * STRIDE:]
    with TemporaryDirectory(dir=WORK) as tmp:
        program = compile_tool(Path(tmp), 'clusters')
        encoded = subprocess.check_output([program, str(WIDTH)], input=tail)
    boundary = 128 * WIDTH * 4
    means = bytearray()
    for i, center in enumerate(struct.iter_unpack(f'<{WIDTH}f', encoded[:boundary])):
        means += struct.pack('<QHH', i, 0, 0) + quantize(center)
    records[8 << 48] = means
    for j, (cluster,) in enumerate(struct.iter_unpack('<I', encoded[boundary:])):
        records.setdefault(9 << 48 | cluster, bytearray()).extend(tail[STRIDE*j:STRIDE*(j+1)])
    # Multiplicative hash with packed ranges, identical for both kinds of row.
    bits = len(records).bit_length() - 1
    slot = lambda k: ((k * 0x9e3779b97f4a7c15) & ((1 << 64)-1)) >> (64-bits)
    counts = [0]*(1 << bits)
    directory, payload = bytearray(), bytearray()
    for k in sorted(records, key=slot):
        chunk = records[k]
        assert 0 < len(chunk) <= 4096*STRIDE and len(chunk) % STRIDE == 0
        directory += struct.pack('<QII', k, len(payload), len(chunk)//STRIDE)
        payload += chunk
        counts[slot(k)] += 1
    assert max(counts) <= 64
    offsets, n = bytearray(), 0
    for count in counts+[0]:
        offsets += struct.pack('<I', n)
        n += count
    start = 24 + len(offsets) + len(directory)
    header = struct.pack('<6I', 0x3152424B, start+len(payload), bits, n, start, WIDTH)
    dest.write_bytes(header + offsets + directory + payload)
    print(sum(k >> 48 in (1, 2, 3, 5, 6) for k in records), 'context features,', len(buckets), 'keys,',
          sum(map(len, buckets.values())), 'readings,', dest.stat().st_size, 'bytes')


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--reuse', action='store_true', help='Only repack existing learned weights')
    args = cli.parse_args()
    if sys.byteorder != 'little':
        raise SystemExit('Requires a little-endian host')
    WORK.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=WORK) as tmp:
        stage = Path(tmp)
        if not args.reuse:
            fit(stage)
        pack(stage / 'initials.kbr')
        (stage / 'initials.kbr').replace(LANG / 'initials.kbr')
