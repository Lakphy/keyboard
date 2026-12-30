"""Single missing letter and clean spelling diagnostics.

Compare every input with an isolated baseline. The generated sample is
disjoint by word and spelling from earlier single-edit stress targets.
With --natural, also check correctly spelled short runs from the old v5
regression corpus. Those are automatically transcribed controls, not an
independent holdout. No raw sentences or individual outputs are exported.
"""
import argparse
import csv
from hashlib import sha256
from pathlib import Path
import re

import correction
import correction_holdout as holdout


def digest(text):
    return sha256(text.encode()).hexdigest()


def omissions():
    if not holdout.CASES.is_file():
        raise SystemExit("Run python3 -B Tests/Regression/correction_holdout.py --prepare first")
    expected = "1a50a00f4c316f94cb4d4a10a33cd76c81b73b20a537829dd16d140f1de88065"
    if sha256(holdout.CASES.read_bytes()).hexdigest() != expected:
        raise ValueError("Historical spelling exclusions changed")
    with holdout.CASES.open(encoding="utf-8") as f:
        prior = list(csv.DictReader(f, delimiter="\t"))
    used = {r["target"] for r in prior} | set(correction.WORDS[1::2])
    spellings = {r["clean"] for r in prior} | set(correction.WORDS[::2])
    noisy = {r["code"] for r in prior}
    rows = holdout.data()
    cases = []
    for (word, parts), weight in sorted(rows.items(), key=lambda item: digest("v8:" + str(item[0]))):
        code = "".join(parts)
        if len(word) > 4 or weight < 500 or word in used or code in spellings:
            continue
        index = int(digest("omit:" + word), 16) % len(code)
        variant = code[:index] + code[index+1:]
        if variant in noisy:
            continue
        used.add(word)
        spellings.add(code)
        noisy.add(variant)
        cases.append((variant, code, word))
        if len(cases) == 5000:
            break
    if len(cases) != 5000:
        raise ValueError("Insufficient distinct targets")
    return cases


def natural():
    import v5
    (static, _, _), _ = v5.prepare(False, False)
    from pypinyin import lazy_pinyin
    cases = {}
    for event in static:
        text = event.context + event.target
        syllables = lazy_pinyin(text)
        if len(syllables) != len(text):
            continue
        for width in (2, 3, 4):
            code = "".join(syllables[-width:])
            if re.fullmatch("[a-z]{4,19}", code):
                cases.setdefault(code, text[-width:])
    return sorted(cases.items())


def report(args, name, cases):
    fingerprint = digest("".join(f"{code}\t{word}\n" for code, word in cases))
    frozen = {
        "omitted": "452a4fe38b40b80ebd7a34aa0992595354b4b0423d8495bbde17538f4b24de79",
        "clean": "06fc3444012aecf7f63adf5d6e1bcef0351ed442e43ab246f07776f67797952c",
        "v5-natural": "cd676f799f8e6384f76c1d6d7c251ccc524539e402391dbc29d301ff8bc7e0c9",
    }
    if frozen[name] != fingerprint:
        raise ValueError("Frozen spelling cases changed")
    print(name, len(cases), fingerprint, flush=True)
    if args.prepare:
        return
    previous, current = correction.paired([("-", code) for code, _ in cases], args.tool,
                                           args.index, args.index.with_name("contexts.kbl"), args.baseline_dir)
    print("top\tbefore\tafter\tgained\tlost")
    for k in (1, 5, 9):
        scores = [(word in a[:k], word in b[:k]) for (_, word), a, b in zip(cases, previous, current, strict=True)]
        print(k, sum(a for a, b in scores), sum(b for a, b in scores),
              sum(b and not a for a, b in scores), sum(a and not b for a, b in scores), sep="\t")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare", action="store_true")
    mode.add_argument("--baseline-dir", type=Path)
    parser.add_argument("--tool", type=Path, default=Path(".build/release/keyboard-tool"))
    parser.add_argument("--index", type=Path, default=Path("build/pinyin.kbd"))
    parser.add_argument("--natural", action="store_true")
    args = parser.parse_args()
    cases = omissions()
    report(args, "omitted", [(variant, word) for variant, _, word in cases])
    report(args, "clean", [(code, word) for _, code, word in cases])
    if args.natural:
        report(args, "v5-natural", natural())
