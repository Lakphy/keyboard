"""Paired one-shot v19 replay. See Docs/Benchmarks/engine-v19-blind-plan.md."""
import argparse
from collections import Counter, defaultdict
import csv
from io import TextIOWrapper
from itertools import chain
import json
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
import urllib.request
from zipfile import ZipFile

import holdout
import v5
import v5_data as data
import v9_holdout as v9
import v10_holdout as v10
import v12_holdout as previous
import v13b_holdout as second
import v13b_personal as personal

ROOT = data.base.ROOT
WORK = ROOT / "build/v19/eval"
INDUSTRY = ROOT / "build/v19/expanded/industry.txt"
INDUSTRY_HASH = "dc523607f8305df3bf0203741d063f80863e1ae8adfc7e71ae5faf64f32940f8"
SOURCES = {
    "dialogue.zip": (
        "https://raw.githubusercontent.com/liuzeming01/DuRecDial/1309cc072afd0b832e899e49c62906e700ff6acf/data.zip",
        "14f1823f31d360cba6d3b72f1676cbe9e2bb449dfcebceefdc36fdccea2e6dba"),
    "vue.zip": (
        "https://codeload.github.com/vuejs-translations/docs-zh-cn/zip/8913dbccca4c5004f51d2f54c5e1c42e284b7cd9",
        "31705f72354446d7a577a3903f6243b34f50decb305db3f527d42fe92eb05528"),
    "shopping.zip": (
        "https://raw.githubusercontent.com/SophonPlus/ChineseNlpCorpus/a0b781d72158bde242c0626c9e354d2b328865ff/"
        "datasets/online_shopping_10_cats/online_shopping_10_cats.zip",
        "6816ded66fde9d0927ecbd370b5e12d0174d1abac35192ec014ac2a0a8d25858"),
    "cluener.zip": (
        "https://storage.googleapis.com/cluebenchmark/tasks/cluener_public.zip",
        "6dcc30e233034ecd91675182db690be187e61c5a3b5e96bf9f6b971ba8f132fa"),
}
SIZES = {"durecdial": 5000, "vue": 2000, "shopping": 3000, "cluener": 2000}
ROW_HASH = "7cd4066ec04924a8d4034aeb6fce1d7f9624c6ce0e4417fde727a13d04a472bb"
WINDOW_HASH = "4258bf405ab82e074e9b17a0efa7cec2fe364e0039423e40aaf8905a8911a00a"
AUDIT_HASH = "b185e149033ff98b50ec7343ea6c617993dbb9022fc22bccd3f6f509ff1f6179"
TASK_HASH = "54531e5508490769e570f4bab587f0c7f83c7d09792bfa716e32a329c5a39045"


def verify(fetch):
    WORK.mkdir(parents=True, exist_ok=True)
    for name, (url, expected) in SOURCES.items():
        path = WORK / name
        if fetch and not path.exists():
            with urllib.request.urlopen(url, timeout=180) as response:
                raw = response.read()
            if data.base.digest(raw) != expected:
                raise SystemExit(f"下载校验失败 {name}")
            with path.open("xb") as stream:
                stream.write(raw)
        if data.base.file_digest(path) != expected:
            raise SystemExit(f"本地校验失败 {name}")


def utterances():
    with ZipFile(WORK / "dialogue.zip") as z:
        with z.open("data/zh_test.txt") as stream:
            for i, line in enumerate(stream):
                for turn in json.loads(line)["conversation"]:
                    yield "durecdial", str(i), turn.replace(" ", "")
    with ZipFile(WORK / "vue.zip") as z:
        for path in sorted(z.namelist()):
            if not re.search(r"/src/(guide|api|tutorial)/.*\.md$", path):
                continue
            text = re.sub(r"(?s)`{3}.*?`{3}|<!--.*?-->|<script.*?</script>", "\n", z.read(path).decode())
            yield "vue", path, re.sub(r"`[^`\n]*`|<[^>\n]*>", " ", text)
    with ZipFile(WORK / "shopping.zip") as z:
        with TextIOWrapper(z.open("online_shopping_10_cats.csv"), encoding="utf-8-sig", newline="") as f:
            for record in csv.DictReader(f):
                if record["cat"] != "酒店" and record["review"]:
                    text = record["review"]
                    yield "shopping", data.key("shopping", text), text
    with ZipFile(WORK / "cluener.zip") as z:
        for split in ("test.json", "dev.json"):
            with z.open(split) as stream:
                for line in stream:
                    text = json.loads(line)["text"]
                    yield "cluener", data.key("cluener", text), text


def sample():
    counts, seen, buckets = Counter(), set(), defaultdict(list)
    for source, unit, line in utterances():
        for text in data.base.HAN.findall(line):
            if 6 <= len(text) <= 64 and text not in seen:
                seen.add(text)
                buckets[source].append((source, unit, text))
                counts[source, "unique"] += 1
    rows = []
    for source, n in SIZES.items():
        if len(buckets[source]) < n:
            raise SystemExit(f"{source} 材料不足")
        ranked = sorted(buckets[source], key=lambda row: data.key("v19", source, row[-1]))
        rows.extend(ranked[:n])
        counts[source, "sample"] = n
    return rows, counts


def historical(fetch):
    yield from second.historical(fetch)
    second.verify(fetch)
    for _, _, line in second.utterances():
        yield from data.base.HAN.findall(line)
    for record in chain(personal.corpus.records(fetch), personal.incoming(fetch)):
        yield from data.base.HAN.findall(record["content"])


def audit(rows, spans, fetch):
    for name, (_, expected) in data.base.TRAIN_FILES.items():
        if data.base.file_digest(data.base.TRAINING / "source" / name) != expected:
            raise SystemExit(f"训练流校验失败 {name}")
    if data.base.file_digest(data.v4.EXTRA) != data.v4.EXTRA_HASH:
        raise SystemExit("附加训练流校验失败")
    tails = [(src, unit, text[cut-4:]) for (src, unit, text), (cut, _) in zip(rows, spans, strict=True)
             if cut >= 4]
    if data.base.file_digest(INDUSTRY) != INDUSTRY_HASH:
        raise SystemExit("行业训练流校验失败")
    probes = rows + tails
    for (src, unit, text), (_, selected) in zip(rows, spans, strict=True):
        probes.extend((src, unit, text[a-4:b]) for a, b in selected)
    history = data.scan(probes, chain(data.historical_texts(), historical(fetch)))
    with INDUSTRY.open(encoding="utf-8") as lines:
        training = data.scan(probes, chain(data.training_texts(), (s.strip() for s in lines)))
    return [[h[0], *t] for h, t in zip(history, training, strict=True)]


def cases(rows, spans, marks, counts):
    n = len(rows)
    # v10 handles mixed inputs, typed windows, and long histories. Filter
    # all tail events separately, including single-character targets.
    extra = sum(cut >= 4 for cut, _ in spans)
    static, typed = v10.cases(rows, spans, marks[:n] + marks[n+extra:], counts)
    index, offset = 0, n
    retained, seen = [], set()
    for (src, unit, text), (cut, _), (old, known, _) in zip(rows, spans, marks[:n], strict=True):
        if cut < 4:
            continue
        overlap, trained, bits = marks[offset]
        offset += 1
        if old or known:
            continue
        event = static[index]
        index += 1
        if (event.source, event.unit, event.context, event.target, event.unseen) != (
                src, unit, text[max(0, cut-12):cut], text[cut:], not (bits & 1)):
            raise SystemExit("末词与抽样词界不一致")
        key = text[cut-4:]
        if overlap or trained or key in seen:
            reason = "tail_history" if overlap else "tail_train" if trained else "tail_repeat"
            counts[src, reason] += 1
            continue
        seen.add(key)
        counts[src, "strict"] += 1
        retained.append(event)
        if len(event.target) > 1:
            counts[src, "multi"] += 1
            if cut > 12:
                retained.append(event._replace(context=text[max(0, cut-48):cut], labels=("tail-long",)))
                counts[src, "tail_long"] += 1
    if offset != n + extra or index != sum(counts[s, "tail"] for s in SIZES):
        raise SystemExit("末词复核数目不一致")
    return retained + static[index:], typed


def cached(name, expected, builder):
    path = WORK / (name + ".json")
    if path.is_file() and data.base.file_digest(path) == expected:
        return json.loads(path.read_bytes())
    raw = json.dumps(builder(), separators=(",", ":")).encode()
    if data.base.digest(raw) != expected:
        raise SystemExit(f"{name} 与冻结缓存不符")
    path.write_bytes(raw)
    return json.loads(raw)


def prepare(fetch):
    verify(fetch)
    rows, counts = sample()
    if data.base.digest(json.dumps(rows, separators=(",", ":")).encode()) != ROW_HASH:
        raise SystemExit("原始抽样与锁定版本不符")
    with TemporaryDirectory(dir=WORK) as tmp:
        for name in ("thulac.whl", "pypinyin.whl"):
            wheel = data.WORK / name
            if data.base.file_digest(wheel) != data.SOURCES[name][1]:
                raise SystemExit(f"{name} 校验失败")
            path = WORK / "windows.json"
            if name == "thulac.whl" and path.exists() and data.base.file_digest(path) == WINDOW_HASH:
                continue
            with ZipFile(wheel) as archive:
                for member in archive.namelist():
                    if member.startswith(name.split(".")[0] + "/"):
                        archive.extract(member, tmp)
        sys.path.insert(0, tmp)
        try:
            spans = cached("windows", WINDOW_HASH, lambda: v9.windows(rows))
            marks = cached("audit", AUDIT_HASH, lambda: audit(rows, spans, fetch))
            tasks = cases(rows, spans, marks, counts)
        finally:
            sys.path.pop(0)
    digest = data.base.digest(json.dumps(tasks, ensure_ascii=False, separators=(",", ":")).encode())
    print("任务清单 SHA-256", digest, flush=True)
    if digest != TASK_HASH:
        raise SystemExit("任务或注音与锁定版本不符")
    return tasks, counts


def coverage(counts):
    fields = ("unique", "sample", "history", "train", "tail", "tail_history", "tail_train", "tail_repeat",
              "strict", "multi", "windows", "window_history", "window_train", "repeat", "unreadable",
              "intents", "single", "extend", "complete", "long", "tail_long")
    yield ("source", *fields)
    for source in SIZES:
        yield (source, *(counts[source, key] for key in fields))


def fingerprints(old, new):
    plan = ROOT / "Docs/Benchmarks/engine-v19-blind-plan.md"
    if data.base.file_digest(Path(__file__)) not in plan.read_text():
        raise SystemExit("评测脚本不符合预注册指纹")
    if data.base.file_digest(INDUSTRY) != INDUSTRY_HASH:
        raise SystemExit("行业训练流与锁定版本不符")
    rows = second.fingerprints(old, new)
    rows.extend((name, data.base.file_digest(WORK / name)) for name in SOURCES)
    for path in (Path(__file__), Path(personal.__file__), INDUSTRY, plan):
        rows.append((path.name, data.base.file_digest(path)))
    return rows


def add_dialogue(groups):
    for (stage, source, label, subset), pairs in list(groups.items()):
        if source == "all" and stage in ("initial-context", "static"):
            spoken = [p for p in pairs if p[0][0] == "durecdial"]
            if spoken:
                groups["dialogue-" + stage, source, label, subset] = spoken


def effort(observations):
    """Both engines can commit the reference from the full spelling in one selection."""
    yield ("source", "policy", "engine", "total", "eligible", "hanzi", "esc", "numbers",
           "keys", "keys_per_100_hanzi")
    for source in ("all", *SIZES):
        rows = [row for row in observations if source == "all" or row[0] == source]
        paired = [row for row in rows if all(row[-1])]
        hanzi = sum(row[1] for row in paired)
        if not hanzi:
            raise SystemExit("未找到共同全拼命中的目标")
        for policy in ("full", "initial", "initial+extend"):
            for i, engine in enumerate(("old", "new")):
                keys = escapes = numbers = 0
                for _, size, short, extra, full_length, full in paired:
                    chosen = 0
                    if policy != "full":
                        keys += size
                        chosen = short[i]
                        if not chosen and policy == "initial+extend" and extra is not None:
                            keys += 1
                            chosen = extra[i]
                        if not chosen:
                            escapes += 1
                            keys += 1
                    if not chosen:
                        keys += full_length
                        chosen = full[i]
                    keys += 1
                    numbers += chosen > 1
                yield (source, policy, engine, len(rows), len(paired), hanzi, escapes,
                       numbers, keys, f"{100 * keys / hanzi:.3f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare", action="store_true")
    mode.add_argument("--baseline-dir", type=Path)
    parser.add_argument("--fetch", action="store_true")
    parser.add_argument("--current-dir", type=Path, default=ROOT / "build/v19/frozen")
    parser.add_argument("--output", type=Path, default=WORK / "report")
    args = parser.parse_args()
    if args.fetch and not args.prepare:
        parser.error("正式回放前请先单独准备已校验语料")
    tasks, counts = prepare(args.fetch)
    for row in coverage(counts):
        print(*row, sep="\t")
    if args.prepare:
        return
    if args.output.exists() and any(args.output.iterdir()):
        parser.error("评测目录已含文件，拒绝覆盖")
    old, new = [(folder / "keyboard-tool", folder / "pinyin.kbd", folder / "contexts.kbl")
                for folder in (args.baseline_dir, args.current_dir)]
    before = fingerprints(old, new)
    baseline = ROOT / "Docs/Benchmarks/engine-v13b-blind-hashes.tsv"
    expected = {k[4:]: v for k, v in csv.reader(baseline.read_text().splitlines(), delimiter="\t")
                if k.startswith("new_")}
    actual = {k[4:]: v for k, v in before if k.startswith("old_")}
    if actual != expected:
        parser.error("需要指定完整的 v13b 冻结基线")
    args.output.mkdir(parents=True, exist_ok=True)
    hashes = [("tasks", TASK_HASH), ("rows", ROW_HASH), ("windows", WINDOW_HASH), ("audit", AUDIT_HASH)]
    v5.write(args.output / "hashes.tsv", hashes + before)
    v5.write(args.output / "coverage.tsv", coverage(counts))
    print("程序和任务已冻结，开始配对回放", flush=True)
    groups, history, changes, costs = previous.compare(old, new, *tasks)
    if before != fingerprints(old, new):
        raise SystemExit("评测期间程序、脚本或模型发生变化")
    add_dialogue(groups)
    print("回放完成，计算分层置信区间", flush=True)
    v5.write(args.output / "transitions.tsv", v9.transitions(changes))
    v5.write(args.output / "effort.tsv", effort(costs))
    for name, paired in (("summary", groups), ("history", history)):
        rows = ([cell if cell != "" else "NA" for cell in row] for row in holdout.summary(paired))
        path = args.output / (name + ".tsv")
        v5.write(path, rows)
        print(name, "SHA-256", data.base.file_digest(path), flush=True)


if __name__ == "__main__":
    main()
