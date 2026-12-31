"""Fit the on-device initials reranker on local Common Voice and LCCC training data.

Run after generating build/pinyin.kbd and populating build/association/source
as in Tools/Language/corpus.py. No evaluation text or user data is read.
"""
import gzip
import hashlib
import itertools
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from corpus import ROOT, SOURCES, WORK


def vocabulary():
    result = {}
    for name in ('pinyin.tsv', 'Language/conversation.tsv'):
        for line in (ROOT / 'Data' / name).read_text(encoding='utf-8').splitlines():
            if line.startswith('#') or not line.strip():
                continue
            spelling, word, freq = line.split('\t')
            if len(word) <= 4 and len(word) == len(spelling.split()):
                cost = math.log(80_000_000 / max(1, int(freq)))
                if word not in result or cost < result[word][0]:
                    result[word] = cost, ''.join(x[0] for x in spelling.split())
    return result


def segment(text, lexicon):
    # Same 1–4 character dictionary cost as Tools/Language/topics.cpp.
    cost = [0.] * (len(text) + 1)
    widths = [1] * len(text)
    for i in reversed(range(len(text))):
        cost[i] = cost[i + 1] + 18
        for j in range(i + 1, min(i + 4, len(text)) + 1):
            entry = lexicon.get(text[i:j])
            if entry and cost[j] + entry[0] < cost[i]:
                cost[i] = cost[j] + entry[0]
                widths[i] = j - i
    i = 0
    while i < len(text):
        j = i + widths[i]
        if i >= 2 and widths[i] >= 2:
            target = text[i:j]
            yield text[max(0, i - 12):i], lexicon[target][1], target
        i = j


def samples():
    lexicon = vocabulary()
    # The embedding trainer uses LCCC and articles. These three Common
    # Voice files were used by the character model but not by that trainer.
    seen = set()
    for name in ('cn.txt', 'sentence-collector.txt', 'wiki.zh-cn.txt'):
        data = (WORK / 'source' / name).read_bytes()
        if hashlib.sha256(data).hexdigest() != SOURCES[name][1]:
            raise ValueError(f'Unexpected Common Voice training stream: {name}')
        for line in data.decode('utf-8').splitlines():
            valid = int(hashlib.sha256(line.encode('utf-8')).hexdigest()[:8], 16) % 10 == 0
            for text in re.findall('[一-鿿]{4,}', line):
                for item in segment(text, lexicon):
                    if item in seen:
                        continue
                    seen.add(item)
                    yield 0, int(valid), *item


    name = 'lccc_base_train.jsonl.gz'
    source = WORK / 'source' / name
    with source.open('rb') as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
        if digest.hexdigest() != SOURCES[name][1]:
            raise ValueError('Unexpected LCCC training stream')
    with gzip.open(source, 'rt', encoding='utf-8') as stream:
        for line in itertools.islice(stream, 26000):
            valid = int(hashlib.sha256(line.encode('utf-8')).hexdigest()[:8], 16) % 10 == 0
            for span in json.loads(line):
                context = ''
                for word in span.split():
                    if len(context) >= 2 and 2 <= len(word) <= 4 and word in lexicon:
                        item = (context, lexicon[word][1], word)
                        if item not in seen:
                            seen.add(item)
                            yield 1, int(valid), *item
                    context = (context + word)[-12:] if re.fullmatch('[一-鿿]+', word) else ''


def compile_ranker(main, output):
    """Build the Swift shortlist shared by the linear and neural trainers."""
    modules = """Lexicon ContinuationLexicon SpellingPrefixes ContinuationMemory ContinuationIndex
        InitialsRanking InitialsDomains InitialsContinuation TopicIndex AssociationModel WordLinkIndex
        ContinuationRanking InitialsIndex InitialsRanker NeuralRanker InitialsGrammar
        LearningStore ExpertRanker""".split()
    sources = [ROOT / 'Sources/KeyboardPinyin' / (m + '.swift') for m in modules]
    subprocess.run(['swiftc', '-O', '-whole-module-optimization', *sources, main,
                    '-o', output], cwd=ROOT, check=True)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir=WORK) as temporary:
        exe = Path(temporary) / 'fit'
        compile_ranker(HERE / 'main.swift', exe)
        with tempfile.TemporaryFile(dir=temporary, mode='w+', encoding='utf-8') as data:
            for item in samples():
                print(*item, sep='\t', file=data)
            data.seek(0)
            subprocess.run([exe], cwd=ROOT, stdin=data, check=True)
