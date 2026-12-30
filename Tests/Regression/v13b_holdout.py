"""One-shot replication on fresh sources after the v13 static regression."""
import argparse
from collections import Counter, defaultdict
import csv
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import urllib.request
from zipfile import ZipFile

import holdout
import v5
import v5_data as data
import v7_extra as prior
import v9_holdout as v9
import v10_holdout as v10
import v12_holdout as previous
import v13_holdout as first

ROOT = data.base.ROOT
WORK = ROOT / "build/v13b/eval"
CHAT = "https://raw.githubusercontent.com/candlewill/Dialog_Corpus/a263af977a83a243d5e8e60b5ba9696e0e6347fa/"
SOURCES = {
    "xiaohuangji50w_nofenci.conv.zip": (
        CHAT + "xiaohuangji50w_nofenci.conv.zip",
        "bc81888f6f6c243f204b4c8d74e94775162592250e93e49ed14b9c87f0ddb9ad"),
    "egret-wenda-corpus.zip": (
        CHAT + "egret-wenda-corpus.zip",
        "1069f1cd76098ee6e5b74ea4cf92427a33505e123806395b0654efd266c5bc43"),
    "bq_corpus.zip": ("https://bj.bcebos.com/paddlenlp/datasets/bq_corpus.zip",
                      "e882e6c7d942cdb3060db2cc67a9c51ee94a8ac1b01c2ac070e899ed542a5b74"),
    "waimai_10k.csv": (
        "https://raw.githubusercontent.com/SophonPlus/ChineseNlpCorpus/a0b781d72158bde242c0626c9e354d2b328865ff/"
        "datasets/waimai_10k/waimai_10k.csv",
        "b8b5c11c00b51578d35937fca56e03a126b45381f1ea4b22893237cb377a26fe"),
}
SIZES = {"chat": 4000, "egret": 2000, "bq": 3000, "waimai": 3000}
ROW_HASH = "38420321b4b82d405dbe3a360dd152c30afcf32c838b7a0bdd0575cd58fb7ca2"
WINDOW_HASH = "b77ab5167d4d5c3c12c6d3bec74f92aad2963aae2dbfa9bd2defa0b9790c26b8"
AUDIT_HASH = "16d0fdc3d4b417092859c372301f3adcd3e886c83d54fb0a12d678f6b7974cf5"
TASK_HASH = "5ae1f40c2d27fb0298911f77686b734a962a8929f5d6dd750f1262c38e53c6de"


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
    with ZipFile(WORK / "xiaohuangji50w_nofenci.conv.zip") as z:
        unit = -1
        with z.open("xiaohuangji50w_nofenci.conv") as stream:
            for raw in stream:
                line = raw.decode("utf-8").rstrip("\r\n")
                if line == "E":
                    unit += 1
                elif line.startswith("M ") and unit >= 0:
                    yield "chat", str(unit), line[2:]
    with ZipFile(WORK / "egret-wenda-corpus.zip") as z:
        root = "egret-wenda-corpus-master/egret_wenda_"
        messages = {}
        for line in z.read(root + "lines.txt").decode().splitlines():
            key, _, content = line.split(" +++$+++ ")
            messages[int(key)] = content
        for unit, line in enumerate(z.read(root + "conversations.txt").decode().splitlines()):
            pair = json.loads(line.rsplit(" +++$+++ ", 1)[1])
            for key in pair:
                yield "egret", str(unit), messages[key]
    with ZipFile(WORK / "bq_corpus.zip") as z:
        for line in z.read("bq_corpus/test.tsv").decode("utf-8-sig").splitlines():
            first_question, _ = line.split("\t")
            yield "bq", data.key("bq", first_question), first_question
    with (WORK / "waimai_10k.csv").open(encoding="utf-8-sig", newline="") as f:
        for record in csv.DictReader(f):
            text = record["review"]
            yield "waimai", data.key("waimai", text), text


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
        ranked = sorted(buckets[source], key=lambda row: data.key("v13b", source, row[-1]))
        rows.extend(ranked[:n])
        counts[source, "sample"] = n
    return rows, counts


def historical(fetch):
    yield from first.historical(fetch)
    first.verify(fetch)
    for _, _, line in first.utterances():
        yield from data.base.HAN.findall(line)


def audit(rows, spans, fetch):
    for name, (_, expected) in data.base.TRAIN_FILES.items():
        if data.base.file_digest(data.base.TRAINING / "source" / name) != expected:
            raise SystemExit(f"训练流校验失败 {name}")
    if data.base.file_digest(data.v4.EXTRA) != data.v4.EXTRA_HASH:
        raise SystemExit("附加训练流校验失败")
    tails = [(src, unit, text[cut-4:]) for (src, unit, text), (cut, _) in zip(rows, spans, strict=True)
             if cut >= 4]
    return prior.audit(rows + tails, spans, historical(fetch))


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
    rows = first.fingerprints(old, new)
    rows.extend((name, data.base.file_digest(WORK / name)) for name in SOURCES)
    rows.append(("v13b_holdout.py", data.base.file_digest(Path(__file__))))
    return rows


def add_dialogue(groups):
    # Keep the original (source, dialogue) clusters to resample chat and
    # Egret independently. The denominator is all retained words together.
    for (stage, source, label, subset), pairs in list(groups.items()):
        if source == "all" and stage in ("initial-context", "static"):
            spoken = [p for p in pairs if p[0][0] in ("chat", "egret")]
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
    parser.add_argument("--current-dir", type=Path, default=ROOT / "build/v13b/frozen")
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
    baseline = ROOT / "Docs/Benchmarks/engine-v12-blind-hashes.tsv"
    expected = {k[4:]: v for k, v in csv.reader(baseline.read_text().splitlines(), delimiter="\t")
                if k.startswith("new_")}
    actual = {k[4:]: v for k, v in before if k.startswith("old_")}
    if actual != expected:
        parser.error("需要指定完整的 v12 冻结基线")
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
