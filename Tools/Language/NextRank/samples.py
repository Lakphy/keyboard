"""Deterministic training positions, strictly from the KBS1 training split."""
import gzip
import json
import math
import re
import sys
from pathlib import Path
from itertools import islice

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from articles import verify
from corpus import ROOT, SOURCES, WORK as CHAT
from topics import WORK as ARTICLES, ZH


def lexicon():
    costs = {}
    for path in (ROOT / 'Data/pinyin.tsv', ROOT / 'Data/Language/conversation.tsv'):
        with path.open(encoding='utf-8') as stream:
            for line in stream:
                if line.startswith('#'):
                    continue
                fields = line.split('\t')
                if len(fields) < 3 or not 0 < len(fields[1]) <= 4:
                    continue
                text = fields[1]
                cost = math.log(80000000 / max(1, float(fields[2])))
                costs[text] = min(costs.get(text, 100), cost)
    return costs


def segment(text, costs):
    # Use the same dictionary costs as the KBS1 article counter.
    n = len(text)
    best = [0.] * (n + 1)
    step = [0] * n
    for i in range(n - 1, -1, -1):
        best[i] = 18 + best[i + 1]
        step[i] = i + 1
        for j in range(i + 1, min(i + 4, n) + 1):
            trial = costs.get(text[i:j], 100) + best[j]
            if trial < best[i]:
                step[i], best[i] = j, trial
    i = 0
    while i < n:
        yield text[i:step[i]]
        i = step[i]


def chat(path):
    with gzip.open(path, 'rt', encoding='utf-8') as stream:
        for line in stream:
            for text in json.loads(line):
                for part in re.findall('[一-鿿 ]+', text):
                    if 6 <= len(part.replace(' ', '')) <= 64:
                        yield part.split()


def articles(path):
    costs = lexicon()
    with path.open(encoding='utf-8') as stream:
        for text in stream:
            text = text.strip()
            if 6 <= len(text) <= 64:
                yield list(segment(text, costs))


def take(source, name, count):
    # Two positions per clause at most. Use a fixed modulus to vary offsets
    # without changing the outcome between Python versions.
    for i, words in enumerate(islice(source, count)):
        context = ''
        inside = []
        for j, word in enumerate(words):
            if len(context) >= 4 and 1 <= len(word) <= 4:
                row = name + '\t' + context[-12:] + '\t' + word
                if j + 1 == len(words):
                    print(row)
                else:
                    inside.append(row)
            context += word
        if inside:
            print(inside[(i * 2654435761) % len(inside)])


if __name__ == '__main__':
    path = CHAT / 'source/lccc_base_train.jsonl.gz'
    verify(path, SOURCES[path.name][1])
    verify(ARTICLES / 'zh.txt', ZH)
    take(chat(path), 'chat', 130000)
    take(articles(ARTICLES / 'zh.txt'), 'article', 130000)
