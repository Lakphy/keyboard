"""Predict a character and a two-character word inside held-out LCCC turns.

    python3 -B Tests/Regression/infix.py --tool TOOL --index INDEX --model MODEL \
        --baseline-tool OLD_TOOL --baseline-index OLD_INDEX --baseline-model OLD_MODEL

Both engines receive only the committed left context, with no pinyin or right
context. We score exact observed continuations. Each fragment contributes once
to each task, even when different fragments happen to share a left context.
Keep any --output files local, as they contain excerpts of the test corpus.
"""
import argparse
from contextlib import redirect_stdout
import gzip
import hashlib
import json
from pathlib import Path
import re

from association import Case, add_engine_options, evaluate
import dialogue


SEED = b"keyboard-lccc-base-infix-v1\0"
SIZE = 2000
TASKS_SHA256 = "f699e4b3a6c5a00ac1334408928f7b29c27a5f0fa40b2ae1e9c07a5b7caea0ce"


def previous_sentences(source, dictionary):
    """Rebuild and verify all three dialogue batches before excluding them."""
    batches = ((0, 1500, dialogue.TASKS_SHA256), (1500, 1500, dialogue.RESERVE_SHA256),
               (3000, 2000, dialogue.FRESH_SHA256))
    previous = set()
    with redirect_stdout(None):
        texts = dialogue.turns(source)
        codes, phrases, ambiguous = dialogue.dictionary(dictionary, texts)
        for offset, size, digest in batches:
            samples = dialogue.sample(texts, codes, phrases, offset, size)
            dialogue.make_cases(samples, phrases, ambiguous, digest)
            previous.update(text for text, _ in samples)
    if len(previous) != 5000:
        raise SystemExit("已有三批评测的句子数量异常")
    return previous


def fragments(source):
    """Take complete consecutive Han runs. Never truncate a longer run."""
    data = gzip.decompress(dialogue.verified(source, dialogue.TEST_SHA256))
    return {part for line in data.splitlines() for turn in json.loads(line)
            for part in re.findall("[一-鿿]+", "".join(turn.split())) if 7 <= len(part) <= 16}


def vocabulary(dictionary):
    words = set()
    data = dialogue.verified(dictionary, dialogue.DICT_SHA256)
    for line in data.decode("utf-8").splitlines():
        if line and not line.startswith("#"):
            _, word, _ = line.split("\t")
            if re.fullmatch("[一-鿿]{2,16}", word):
                words.add(word)
    return words


def two_char_starts(text, words, reverse=False):
    """Maximal dictionary match, falling back to one character on no match."""
    consumed = 0
    while consumed < len(text):
        remaining = len(text) - consumed
        for width in range(remaining, 0, -1):
            start = remaining - width if reverse else consumed
            if width == 1 or text[start:start + width] in words:
                break
        if width == 2 and start >= 2 and start + 4 <= len(text):
            yield start
        consumed += width


def key(task, text, position=0):
    return hashlib.sha256(SEED + task + b"\0" + text.encode("utf-8") + bytes([position])).digest()


def select(texts, words):
    eligible = []
    for text in texts:
        starts = set(two_char_starts(text, words)).intersection(two_char_starts(text, words, True))
        if not starts:
            continue
        word = min(starts, key=lambda i: key(b"word", text, i))
        # The two targets must not overlap. Seven characters leave at least one
        # interior position outside the chosen two-character word.
        positions = (i for i in range(2, len(text) - 2) if i not in (word, word + 1))
        char = min(positions, key=lambda i: key(b"char", text, i))
        eligible.append((text, char, word))
    if len(eligible) < SIZE:
        raise SystemExit("符合正反向分词和左右文要求的片段不足")
    print(f"满足双向最大匹配的片段 {len(eligible)} 条，按固定哈希抽取 {SIZE} 条。")
    return sorted(eligible, key=lambda row: key(b"fragment", row[0]))[:SIZE]


def make_cases(samples):
    cases = [Case("infix-char", t[:i], "-", t[i]) for t, i, _ in samples]
    cases.extend(Case("infix-word", t[:j], "-", t[j:j + 2]) for t, _, j in samples)
    manifest = "".join("\t".join(case) + "\n" for case in cases)
    digest = hashlib.sha256(manifest.encode("utf-8")).hexdigest()
    print(f"任务清单 SHA-256 {digest}")
    if digest != TASKS_SHA256:
        raise SystemExit("重建的句中评测任务与冻结版本不符")
    return cases


def main():
    parser = argparse.ArgumentParser(description="评估 LCCC-base 测试集句中单字和双字词预测")
    parser.add_argument("--source", type=Path, default=dialogue.BUILD / "source/lccc_base_test.jsonl.gz")
    parser.add_argument("--dictionary", type=Path, default=dialogue.BUILD / "baseline/pinyin.tsv")
    add_engine_options(parser)
    args = parser.parse_args()
    if args.baseline_only or (args.baseline_tool and not (args.baseline_model or args.baseline_associate)):
        parser.error("旧版 query 不支持无拼音续写，比较引擎请指定 --baseline-model 或 --baseline-associate")
    previous = previous_sentences(args.source, args.dictionary)
    texts = fragments(args.source) - previous
    print(f"排除已有三批原句后，剩余 {len(texts)} 个不重复的 7–16 字片段。")
    cases = make_cases(select(texts, vocabulary(args.dictionary)))
    print("仅给左文，目标前后各保留至少两字。双向分词一致仍可能误判词界，选样偏向基线表内词。")
    print("按原文逐例精确匹配，其他合理续写可能记为未命中。")
    evaluate(parser, args, cases, aggregate=False)


if __name__ == "__main__":
    main()
