"""Signed-off public input streams only. Whole spans are grouped before training."""
import hashlib
from itertools import islice
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from NextRank.samples import CHAT, ARTICLES, SOURCES, ZH, articles, chat, verify


def write(stream, domain):
    seen = set()
    # Offset past the short spans used by the v9 continuation ranker.
    for words in islice(stream, 380000, 590000):
        text = ''.join(words)
        if len(text) < 5 or text in seen:
            continue
        seen.add(text)
        code = int.from_bytes(hashlib.sha256(text.encode()).digest()[:4], 'big')
        pos = [i for i in range(1, len(words)) if 1 <= len(words[i]) <= 4 and len(''.join(words[:i])) >= 4]
        if pos:
            i = pos[-1] if code & 1 else pos[(code >> 1) % len(pos)]
            context = ''.join(words[:i])[-48:]
            print(domain + 2 * int((code >> 8) % 10 == 0), context, words[i], sep='\t')


if __name__ == '__main__':
    path = CHAT / 'source/lccc_base_train.jsonl.gz'
    verify(path, SOURCES[path.name][1])
    verify(ARTICLES / 'zh.txt', ZH)
    write(chat(path), 0)
    write(articles(ARTICLES / 'zh.txt'), 1)
