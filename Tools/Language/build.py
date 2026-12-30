"""Compile the offline character scorer and suffix-to-word index together."""
from array import array
from collections import defaultdict
from math import log, log1p
from pathlib import Path
import struct
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE.parent / 'Lexicon'))
from collocations import GROUPS

# Buckets contain contiguous 13-byte entries. No hash collisions are accepted
# as matches. The native reader checks the complete packed Unicode key.
BITS = 21
MASK = (1 << 64) - 1
RECORD = struct.Struct('<QbI')
MAGIC = b'KBL2'


def key(text):
    value = 0
    for char in text:
        value = (value << 16) | ord(char)
    return value


def bucket(k):
    return ((k * 0x9E3779B97F4A7C15) & MASK) >> (64 - BITS)


def vocabulary():
    words = {}
    lines = (ROOT / 'Data/pinyin.tsv').read_text(encoding='utf-8').splitlines()
    lines.extend((ROOT / 'Data/Language/conversation.tsv').read_text(encoding='utf-8').splitlines())
    for line in lines:
        if line.startswith('#'):
            continue
        _, word, frequency = line.split('\t')
        if all('一' <= c <= '\u9fff' for c in word):
            words[word] = max(int(frequency), words.get(word, 0))
    return words


def continuations(counts, *, complete_stems=True):
    # Only words from our vocabulary, its meaningful suffixes and authored
    # groups can be shown. Never publish free-running text from the corpus.
    words = vocabulary()
    allowed = {key(w): w for w, f in words.items() if len(w) <= 3 and f >= 8}
    rows = defaultdict(dict)
    avoid = set('艹肏屌妓嫖淫奸婊逼屎尿滚操杀死贱傻蠢癌')
    def offer(context, word, score, source=0):
        if not word or len(word) > 6 or (source < 2 and avoid.intersection(word)):
            return
        row = rows[context]
        if (score, source) > row.get(word, (0, 0)):
            row[word] = (score, source)

    for k, n in counts.items():
        if k < 65536 or n < 18 or k & 65535 == 0x3001:
            continue
        if (k >> (((k.bit_length() - 1) // 16) * 16)) == 0x3000:
            continue
        for size in (1, 2, 3):
            context = k >> (16 * size)
            if not context:
                break
            # Longer suggestions must themselves be established words.
            tail = k & ((1 << (16 * size)) - 1)
            word = allowed.get(tail)
            if not word or (size == 1 and words[word] < 200):
                continue
            seen = counts.get(context, n)
            if n * (250 if size == 1 else 750) < seen or (size == 1 and tail == (context & 65535)):
                continue
            if size == 1 and n < 50 and word not in '了的着吗呢吧啊呀哦过么':
                continue
            # Prefer complete words and plausible phrase endings to stems
            # such as 为什. Utterance boundaries are a soft feature only.
            final = counts.get((tail << 16) | 0x3001, 0)
            boundary = (final + 2) / (counts.get(tail, n) + 40)
            if size > 1 and boundary < 0.002 and words[word] < 1000:
                continue
            score = log(n) + 0.48 * log(n / (seen + 20)) + (2.3 if size > 1 else 0)
            offer(context, word, score + 3.0 + max(-2.8, 0.62 * log(boundary * 10)))

    for word, freq in words.items():
        if len(word) < 2 or freq < 20:
            continue
        for cut in range(1, min(len(word), 5)):
            first, rest = word[:cut], word[cut:]
            # A stem of a longer entry is frequently not a standalone word.
            # Keep idioms, names and compounds intact even when neither half
            # would have survived a free-standing word frequency cutoff.
            if complete_stems and cut >= 2 and first != rest and freq * 2 >= words.get(first, 0):
                offer(key(first), rest, 15 + min(log1p(freq), 9), 1)
                continue
            if freq < 50 or first not in words or (rest not in words and (cut == 1 or freq < 350)):
                continue
            if first == rest or (cut == 1 and freq < 350):
                continue
            score = log1p(freq) + (0 if cut == 1 else 2.3) + (0.7 if len(rest) > 1 else 0)
            offer(key(first), rest, score, 1)
    for weight, heads, tails in GROUPS:
        for head in heads.split():
            if len(head) > 4:
                continue
            for i, tail in enumerate(tails.split()):
                offer(key(head), tail, 9.5 + weight / 200 - i / 10, 2)
    reviewed = set()
    for line in (line for name in ('pairs.txt', 'domain_pairs.txt')
                 for line in (HERE / name).read_text(encoding='utf-8').splitlines()):
        if not line or line.startswith('#'):
            continue
        heads, tails = line.split(':')
        for head in heads.split():
            if len(head) > 4 or head in reviewed:
                raise ValueError('Invalid or repeated history: ' + head)
            reviewed.add(head)
            for i, tail in enumerate(tails.split()):
                if len(tail) > 6 or not all('一' <= c <= '鿿' for c in head + tail):
                    raise ValueError('Invalid pair: ' + head + ' ' + tail)
                offer(key(head), tail, 30 - i, 3)

    output = {}
    for k, row in rows.items():
        if k >> 32 and not any(source == 3 for _, source in row.values()):
            # Trigrams provide reliable next-character evidence but cannot
            # encode two more characters. Blend word completions from the
            # two-character suffix, without duplicating the same unigram.
            shorter = k & 0xffffffff
            if shorter in rows:
                row = row.copy()
                for word, (score, source) in rows[shorter].items():
                    if len(word) <= 1 and source < 2:
                        continue
                    if source == 3:
                        score = 12 - (30 - score) * 0.68
                    else:
                        score -= log((counts.get(shorter, 0) + 80) / (counts.get(k, 0) + 80)) * 0.8 + 0.5
                    row[word] = max(row.get(word, (0, 0)), (score, source))
        top = sorted(row, key=lambda word: (-row[word][0], word))[:16]
        if not top:
            continue
        # Avoid one speculative, uncorroborated completion after a rare prefix.
        if len(top) == 1 and row[top[0]][0] < 7:
            continue
        body = bytearray([len(top)])
        for word in top:
            encoded = word.encode()
            body.append((row[word][1] << 6) | len(encoded))
            body.extend(encoded)
        output[k] = body
    return output


def compile_model(counts, phrases):
    # A Dirichlet prior uses the shorter history's conditional probability.
    # Quantize log(P(next | history) / P(next)) in 1/16 natural log units.
    unigram = sum(n for k, n in counts.items() if 0x4e00 <= k < 65536)
    tokens = unigram + counts[0x3000] + counts[0x3001]
    print(f'{unigram:,} characters; {len(counts):,} n-grams; {len(phrases):,} prediction contexts', flush=True)
    for k in phrases:
        counts.setdefault(k, 0)
    starts = array('I', [0]) * ((1 << BITS) + 1)
    for k in counts:
        starts[bucket(k) + 1] += 1
    for i in range(1, len(starts)):
        starts[i] += starts[i - 1]
    positions = starts[:]
    body = bytearray(len(counts) * RECORD.size)
    lists = bytearray()
    first = 32 + len(starts) * 4 + len(body)
    for k, n in counts.items():
        score = -128
        if n and k < 65536:
            score = min(127, max(-127, round(16 * log(max(n, 400) / 30000))))
        elif n:
            char = k & 65535
            base = max(counts[char], 400) / tokens
            prob = base
            for mask, prior in ((0xffffffff, 800), (0xffffffffffff, 90), (MASK, 36)):
                part = k & mask
                hits = counts.get(part, 0)
                if hits:
                    prob = (hits + prior * prob) / (counts[part >> 16] + prior)
                if k == part:
                    break
            score = min(127, max(-127, round(16 * log(prob / base))))
        if k in phrases:
            offset = first + len(lists)
            lists.extend(phrases[k])
        else:
            offset = 0
        slot = bucket(k)
        RECORD.pack_into(body, positions[slot] * RECORD.size, k, score, offset)
        positions[slot] += 1
    path = ROOT / 'Data/Language/contexts.kbl'
    path.parent.mkdir(exist_ok=True)
    dst = path.with_suffix('.tmp')
    with dst.open('wb') as stream:
        stream.write(struct.pack('<4sIIIIIII', MAGIC, first + len(lists), BITS, len(counts),
                                 len(phrases), first, unigram, 0))
        starts.tofile(stream)
        stream.write(body)
        stream.write(lists)
    dst.replace(path)
    print(f'{path.name}: {path.stat().st_size:,} bytes')


def build(*, complete_stems=True):
    assert sys.byteorder == 'little'
    counts = dict(struct.iter_unpack('<QI', (ROOT / 'build/association/counts.bin').read_bytes()))
    compile_model(counts, continuations(counts, complete_stems=complete_stems))


if __name__ == '__main__':
    build()
