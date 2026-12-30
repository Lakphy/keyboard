"""Disjoint-partition v12 release comparison. No user inputs, no per-case logs.

    python3 -B Tests/Regression/v12_holdout.py --prepare
    python3 -B Tests/Regression/v12_holdout.py --baseline-dir build/v10/installed

Requires the checked, local v3–v10 inputs. All new partitions are in
existing verified archives. Never use these evaluation texts for training.
"""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import blind
import correction
import holdout
import v5
import v5_data as data
import v7_extra as prior
import v8_holdout as v8
import v9_holdout as v9
import v10_holdout as v10

ROOT = data.base.ROOT
WORK = ROOT / 'build/v12/eval'
SOURCES = {
    'duconv': (v8, 'DuConv.zip', ['DuConv/test_1.txt']),
    'dulemon': (v9, 'DuLeMon.zip', ['DuLeMon/self/dev.json', 'DuLeMon/both/dev.json']),
    'iflytek': (data, 'iflytek.zip', ['dev.json']),
    'tnews': (data, 'tnews.zip', ['dev.json']),
    'csl': (v9, 'csl.zip', ['dev.json']),
}
PER_SOURCE = 2500
ROW_HASH = '7def75be760824e5e8d7a97dc04c49fdf064241922880cca07d71eedc9b164dd'
WINDOW_HASH = '5ad6f70b15224975f56072b4e57c6b396be18f2cc23aeb1547290d10d26a8aae'
AUDIT_HASH = '88ae165926402185f8265fd094e1cdf486b4635f40ab3a63d79c91dd20bb7551'
TASK_HASH = 'bbf544bd9460ec8b233501b3f44c475365cdae36db3814f8dd0782bacae6a634'


def utterances():
    for source, (suite, archive, members) in SOURCES.items():
        path = suite.WORK / archive
        if data.base.file_digest(path) != suite.SOURCES[archive][1]:
            raise SystemExit(f"输入校验失败 {archive}")
        with ZipFile(path) as z:
            for member in members:
                with z.open(member) as stream:
                    for unit, line in enumerate(stream):
                        item = json.loads(line)
                        if source == 'duconv':
                            # Several prediction points can share dialogue
                            # history. Cluster conservatively on the opening.
                            history = item['history']
                            key = data.key(source, history[0]) if history else f'empty-{unit}'
                            for turn in [*history, item['response']]:
                                yield source, key, turn.replace(' ', '')
                        elif source == 'dulemon':
                            for turn in item['conversation']:
                                text = turn.split('\t', 1)[0].split(':', 1)[1].replace(' ', '')
                                yield source, f'{member}-{unit}', text
                        else:
                            text = item['abst' if source == 'csl' else 'sentence']
                            yield source, data.key(source, text), text


def sample():
    counts, seen, buckets = Counter(), set(), defaultdict(list)
    for source, unit, line in utterances():
        for text in data.base.HAN.findall(line):
            if 6 <= len(text) <= 64 and text not in seen:
                seen.add(text)
                buckets[source].append((source, unit, text))
                counts[source, 'unique'] += 1
    rows = []
    for source in SOURCES:
        bucket = buckets[source]
        if len(bucket) < PER_SOURCE:
            raise SystemExit(f'{source} 材料不足')
        ranked = sorted(bucket, key=lambda row: data.key('v12', source, row[-1]))
        rows.extend(ranked[:PER_SOURCE])
        counts[source, 'sample'] = PER_SOURCE
    return rows, counts


def historical():
    yield from v10.historical()
    for _, _, line in v10.utterances(False):
        yield from data.base.HAN.findall(line)


def audit(rows, spans):
    # Prefix of length 4 + final word. Keep these probes independent of
    # the single- and multi-character targets chosen by v9.windows.
    additional = [(src, unit, text[cut - 4:]) for (src, unit, text), (cut, _) in zip(rows, spans, strict=True)
                  if cut >= 4 and len(text) - cut >= 2]
    return prior.audit(rows + additional, spans, historical())


def cases(rows, spans, marks, counts):
    size = len(rows)
    extra = len(marks) - size - sum(len(selected) for _, selected in spans)
    if extra < 1:
        raise SystemExit('未找到末词复核标记')
    static, typed = v10.cases(rows, spans, marks[:size] + marks[size+extra:], counts)
    # v10.cases returns the tails first, in the original retained order.
    seen = set()
    index, offset = 0, size
    for (src, unit, text), (cut, _), (old, known, _) in zip(rows, spans, marks[:size], strict=True):
        if cut < 4:
            continue
        multi = len(text) - cut >= 2
        if multi:
            overlap, trained, _ = marks[offset]
            offset += 1
        if old or known:
            continue
        event = static[index]
        if (event.source, event.unit, event.context, event.target) != (src, unit, text[max(0, cut-12):cut], text[cut:]):
            raise SystemExit('末词与完整片段的词界不一致')
        if multi:
            key = text[cut-4:]
            counts[src, 'multi'] += 1
            if not overlap and not trained and key not in seen:
                seen.add(key)
                static[index] = event._replace(labels=(*event.labels, 'tail-strict'))
                counts[src, 'strict'] += 1
            if cut > 12:
                static.append(event._replace(context=text[max(0, cut-48):cut], labels=('tail-long',)))
                counts[src, 'tail_long'] += 1
        index += 1
    if offset != size + extra or index != sum(counts[s, 'tail'] for s in SOURCES):
        raise SystemExit('末词复核数目不一致')
    return static, typed


def cached(name, expected, builder):
    path = WORK / (name + ".json")
    if path.is_file() and data.base.file_digest(path) == expected:
        return json.loads(path.read_bytes())
    raw = json.dumps(builder(), separators=(",", ":")).encode()
    if data.base.digest(raw) != expected:
        raise SystemExit(f"{name} 与冻结缓存不符")
    path.write_bytes(raw)
    return json.loads(raw)


def prepare():
    WORK.mkdir(parents=True, exist_ok=True)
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
            marks = cached("audit", AUDIT_HASH, lambda: audit(rows, spans))
            tasks = cases(rows, spans, marks, counts)
        finally:
            sys.path.pop(0)
    digest = data.base.digest(json.dumps(tasks, ensure_ascii=False, separators=(",", ":")).encode())
    print("任务清单 SHA-256", digest, flush=True)
    if digest != TASK_HASH:
        raise SystemExit("任务或注音与锁定版本不符")
    return tasks, counts


def fingerprints(previous, current):
    hashes = prior.fingerprints(previous, current)
    keys = {name for name, _ in hashes}
    for label, (tool, index, model) in (("old", previous), ("new", current)):
        resources = sorted([*model.parent.glob("*.kb?"), *model.parent.glob("*.mlmodelc")])
        for asset in resources:
            key = f"{label}_{asset.name}"
            if key not in keys and asset not in (index, model):
                hashes.append((key, v10.tree_digest(asset) if asset.is_dir() else data.base.file_digest(asset)))
    for script in ("v8_holdout.py", "v9_holdout.py", "v10_holdout.py", "v12_holdout.py"):
        hashes.append((script, data.base.file_digest(Path(__file__).with_name(script))))
    for source, (suite, name, members) in SOURCES.items():
        with ZipFile(suite.WORK / name) as z:
            for member in members:
                hashes.append((f"{source}/{member}", data.base.digest(z.read(member))))
    for name in ("thulac.whl", "pypinyin.whl"):
        hashes.append((name, data.base.file_digest(data.WORK / name)))
    return hashes


def coverage(counts):
    fields = ("unique", "sample", "history", "train", "tail", "windows", "window_history",
              "window_train", "repeat", "unreadable", "intents", "single", "extend", "complete", "long",
              "multi", "strict", "tail_long")
    yield ("source", *fields)
    for source in SOURCES:
        yield (source, *(counts[source, key] for key in fields))


def effort(observations):
    """Both engines can commit the reference from the full spelling in one selection."""
    yield ("source", "policy", "engine", "total", "eligible", "hanzi", "esc", "numbers",
           "keys", "keys_per_100_hanzi")
    for source in ("all", *SOURCES):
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


def compare(previous, current, static, requests):
    pairs = list(dict.fromkeys((left, code) for _, _, left, code in requests))

    def predict(engine):
        tail = blind.static_lookup(*engine, static)
        _, converted = correction.corrections(pairs, *engine)
        if any(len(row) > 9 for row in converted):
            raise SystemExit("引擎返回范围超出前九")
        return tail, dict(zip(pairs, converted, strict=True))

    with ThreadPoolExecutor(max_workers=2) as pool:
        (before, old), (after, new) = pool.map(predict, (previous, current))

    groups, history, changes = (defaultdict(list) for _ in range(3))
    details, costs = {}, []
    for event in static:
        a, b = before[event.context], after[event.context]
        blind.aggregate(groups, "static", event, list(event.labels), a, b)
        if event.labels in (("long",), ("tail-long",)):
            task = "static" if event.labels == ("long",) else "tail-multi"
            for version, result in (("old", before), ("new", after)):
                blind.aggregate(history, task, event, [version],
                                result[event.context[-12:]], result[event.context])
    for stage, event, left, code in requests:
        a, b = old[left, code], new[left, code]
        blind.aggregate(groups, stage, event, list(event.labels), a, b)
        if stage == "history" and event.labels == ("long",):
            for version, result in (("old", old), ("new", new)):
                blind.aggregate(history, "initial", event, [version], result[left[-12:], code], result[left, code])
        key = event.source, event.unit, event.context, event.target
        ranks = blind.rank(event.target, a), blind.rank(event.target, b)
        if stage == "initial-context":
            if key in details:
                raise SystemExit("词级意图重复")
            details[key] = [ranks, None]
        elif stage in ("extend-last", "expand-first"):
            if stage == "extend-last":
                details[key][1] = ranks
            short = details[key][0]
            transition = short[0], ranks[0], short[1], ranks[1]
            changes[stage, "all"].append(transition)
            if event.unseen:
                changes[stage, "unseen4"].append(transition)
        elif stage == "typo" and event.labels == ("clean",):
            costs.append((event.source, len(event.target), *details.pop(key), len(code), ranks))
    if details or len(costs) != len(changes["extend-last", "all"]) + sum(row[3] is None for row in costs):
        raise SystemExit("全拼与首字母配对数量不符")
    return groups, history, changes, costs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare", action="store_true")
    mode.add_argument("--baseline-dir", type=Path)
    parser.add_argument("--current-dir", type=Path, default=ROOT / "build/v12/frozen")
    parser.add_argument("--output", type=Path, default=WORK / "report")
    args = parser.parse_args()
    tasks, counts = prepare()
    for row in coverage(counts):
        print(*row, sep="\t")
    if args.prepare:
        return
    if args.output.exists() and any(args.output.iterdir()):
        parser.error("评测目录已含文件，拒绝覆盖")
    previous, current = [(folder / "keyboard-tool", folder / "pinyin.kbd", folder / "contexts.kbl")
                         for folder in (args.baseline_dir, args.current_dir)]
    before = fingerprints(previous, current)
    if dict(before)["old_tool"] != "9cac956549b142cb4e9475e9b7c4d83dca59f9091e428ff64da749319985c998":
        parser.error("需要指定已安装的 v10 基线")
    args.output.mkdir(parents=True, exist_ok=True)
    hashes = [("tasks", TASK_HASH), ("rows", ROW_HASH), ("windows", WINDOW_HASH), ("audit", AUDIT_HASH)]
    v5.write(args.output / "hashes.tsv", hashes + before)
    v5.write(args.output / "coverage.tsv", coverage(counts))
    print("程序和任务已冻结，开始配对回放", flush=True)
    groups, history, changes, costs = compare(previous, current, *tasks)
    if before != fingerprints(previous, current):
        raise SystemExit("评测期间程序、脚本或模型发生变化")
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
