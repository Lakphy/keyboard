"""Offline LCCC-base test evaluation. No training data or network access.

    python3 Tests/Regression/dialogue.py --baseline-only \
        --baseline-tool build/association/baseline/keyboard-tool \
        --baseline-index build/association/baseline/pinyin.kbd

To compare, replace --baseline-only with --tool PATH --index PATH --model PATH.
Use --reserve for positions 1501–3000, or --fresh for positions 3001–5000,
in the same seeded hash ordering. The three batches have no shared sentences.
The source and dictionary must match the exact frozen versions below. --output
stores actual utterances and predictions. Keep it in an untracked local folder.

Each target is the single observed completion. Other natural completions may
score as misses. These five tasks use overlapping subsets and are never pooled.
"""
import argparse
from collections import Counter, defaultdict
import gzip
import hashlib
import json
from pathlib import Path
import re

from association import ROOT, Case, add_engine_options, evaluate


BUILD = ROOT / "build/association"
TEST_SHA256 = "cf8757587bdb8f360cc94fc38baadf9e185bad65a26155527a8430c048676016"
DICT_SHA256 = "4692dc734c699a2e59fea08001836aab7273ab74c005b1d2d800007541b69e33"
TASKS_SHA256 = "5370dcda13a75de45f0d4332659f7c9904b971e1c00199164f4a57d923fff2ff"
RESERVE_SHA256 = "0a4c3a328c4e4f64a621c73b3c0287270f3c6625450518fb1ab5ab244ecec726"
FRESH_SHA256 = "a9dec606f0b4a42c138b801183d7c4144f2c743e41a487c01854bcc517f32742"
SEED = b"keyboard-lccc-base-test-v1\0"
SIZE = 1500


def verified(path, digest):
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        raise SystemExit(f"{path} 与冻结的评测输入不一致")
    return data


def turns(path):
    data = gzip.decompress(verified(path, TEST_SHA256))
    unique = set()
    total = 0
    for record in data.splitlines():
        for turn in json.loads(record):
            total += 1
            text = "".join(turn.split()).strip("，。！？!?；;,.…~～")
            if re.fullmatch("[一-鿿]{4,10}", text):
                unique.add(text)
    print(f"共 {total} 条发言，去首尾标点、限 4–10 字纯中文整句、去重后 {len(unique)} 条。")
    return unique


def substrings(text):
    for start in range(len(text)):
        for end in range(start + 2, len(text) + 1):
            yield start, end, text[start:end]


def dictionary(path, texts):
    """Use the pre-upgrade lexicon exclusively. Discard conflicting readings."""
    wanted = {word for text in texts for _, _, word in substrings(text)}
    singles = defaultdict(Counter)
    phrases = {}
    for line in verified(path, DICT_SHA256).decode("utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        key, word, weight = line.split("\t")
        if len(word) != 1 and word not in wanted:
            continue
        syllables = tuple(key.split())
        if len(word) != len(syllables) or not re.fullmatch("[a-z ]+", key):
            continue
        if len(word) == 1:
            singles[word][key] += int(weight)
        elif phrases.setdefault(word, syllables) != syllables:
            phrases[word] = None

    # Only count homophones that are plausible given single-character weights.
    readings, by_code = {}, defaultdict(dict)
    for char, counts in singles.items():
        code, weight = counts.most_common(1)[0]
        if weight > 0 and 100 * weight >= 98 * sum(counts.values()):
            readings[char] = code
            by_code[code][char] = weight
    ambiguous = set()
    for weights in by_code.values():
        total = sum(weights.values())
        for char in weights:
            if any(c != char and 100 * w >= total for c, w in weights.items()):
                ambiguous.add(char)
    return readings, phrases, ambiguous


def sample(texts, readings, phrases, offset=0, size=SIZE):
    valid = {}
    for text in texts:
        if not all(ch in readings for ch in text):
            continue
        codes = tuple(readings[ch] for ch in text)
        if any(w in phrases and phrases[w] != codes[i:j] for i, j, w in substrings(text)):
            continue
        valid[text] = codes
    if len(valid) < offset + size:
        raise SystemExit("符合读音要求的样本不足")
    # Hash ordering gives a reproducible random sample independent of set order.
    chosen = sorted(valid, key=lambda t: hashlib.sha256(SEED + t.encode("utf-8")).digest())[offset:offset + size]
    print(f"基线单字读音权重至少 98% 且与所含词组一致的有 {len(valid)} 条，跳过 {offset} 条后固定抽取 {size} 条。")
    print("选样偏向常见字和读音明确的短句，自动注音仍可能出错。未测试标点、混输或长文本。")
    return [(text, valid[text]) for text in chosen]


def make_cases(samples, phrases, ambiguous, digest=TASKS_SHA256):
    cases = [Case("sentence", "-", "".join(codes), text) for text, codes in samples]
    for group in ("tail-plain", "tail-context"):
        for text, codes in samples:
            if text[-1] in ambiguous:
                context = text[:-1] if group == "tail-context" else "-"
                cases.append(Case(group, context, codes[-1], text[-1]))
    cases.extend(Case("predict-char", text[:-1], "-", text[-1]) for text, _ in samples)
    cases.extend(Case("predict-word", text[:-2], "-", text[-2:])
                 for text, _ in samples if text[-2:] in phrases)
    manifest = "".join("\t".join(case) + "\n" for case in cases)
    if hashlib.sha256(manifest.encode("utf-8")).hexdigest() != digest:
        raise SystemExit("重建的评测任务与冻结版本不符")
    print(f"任务清单 SHA-256 {digest}")
    print("tail 两组只测存在其他权重占比至少 1% 的同音字的末字，分别不给和给出句内前文。")
    print("无拼音续写仅接受原句末字或末双字词，双字词限基线词表内，未做语义分词。")
    return cases


def main():
    parser = argparse.ArgumentParser(description="LCCC-base 测试集短句和续写评测，仅供本地使用")
    parser.add_argument("--source", type=Path, default=BUILD / "source/lccc_base_test.jsonl.gz")
    parser.add_argument("--dictionary", type=Path, default=BUILD / "baseline/pinyin.tsv")
    batches = parser.add_mutually_exclusive_group()
    batches.add_argument("--reserve", action="store_true", help="跳过首批 1500 条，取后续 1500 条")
    batches.add_argument("--fresh", action="store_true", help="跳过两批共 3000 条，取后续 2000 条")
    add_engine_options(parser)
    args = parser.parse_args()
    texts = turns(args.source)
    readings, phrases, ambiguous = dictionary(args.dictionary, texts)
    offset, size, digest = 0, SIZE, TASKS_SHA256
    if args.reserve:
        offset, digest = SIZE, RESERVE_SHA256
    elif args.fresh:
        offset, size, digest = 2 * SIZE, 2000, FRESH_SHA256
    cases = make_cases(sample(texts, readings, phrases, offset, size), phrases, ambiguous, digest)
    evaluate(parser, args, cases, aggregate=False)


if __name__ == "__main__":
    main()
