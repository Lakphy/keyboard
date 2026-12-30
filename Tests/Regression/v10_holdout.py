"""v10 paired benchmark. New source partitions, no local input history.

    python3 -B Tests/Regression/v10_holdout.py --prepare --fetch
    python3 -B Tests/Regression/v10_holdout.py --baseline-dir build/v9/frozen

See Docs/Benchmarks/engine-v10-blind-plan.md for the isolated Rime setup.
Inputs are for local evaluation only. Never export raw examples or predictions.
"""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import blind
import correction
import holdout
import v5
import v5_data as data
import v7_extra as prior
import v9_holdout as v9


ROOT = data.base.ROOT
WORK = ROOT / "build/v10/eval"
SOURCES = {
    "cmnli": (v9.CLUE + "cmnli_public.zip", "cmnli_public/test.json",
              "293e90503f55d2d599a45c016f082470b79448695c1d6f1517466cb3e630997a"),
    "cluewsc2020": (v9.CLUE + "cluewsc2020_public.zip", "test.json",
                    "583fe44a0f55fbc146bbb8d80dcb235c75952af9ec09994e2f76fa27e4561df4"),
    "chid": (v9.CLUE + "chid_public.zip", "test1.1.json",
             "2fcebd646f7d019fbc79978e90476818f4ca34f96bc2eaaa4587985a9f30021f"),
    "c3-m": (data.SOURCES["c3-d-test.json"][0].replace("c3-d-test", "c3-m-test"), None,
             "7d8074be56cf574536a3284bc2d6b04d137694d5e5f5b1368143c0cf3e336822"),
}
PER_SOURCE = 2500
ROW_HASH = "eeb02db5ca2deaaa8d518797f06cb6ce54e9366a06efd2e6d78d5ad99c42f03c"
WINDOW_HASH = "3656837de69f28e3ca0308c40647b76926bb1f6b893b8620a2aa80f9876e8737"
AUDIT_HASH = "7a797a24527536dfd3c29d00a07889b50447207a2158b3368eb9a6074d5bf902"
TASK_HASH = "09433036fd6717fa04007cd1a6badaf98c2708c4327e65316c817ca3d8d3173d"


def utterances(fetch):
    for source, (url, member, expected) in SOURCES.items():
        path = WORK / (source + "-test.json")
        if not path.exists():
            if member:
                with TemporaryDirectory(dir=WORK) as tmp:
                    archive = Path(tmp) / (source + ".zip")
                    data.download(url, archive, fetch)
                    with ZipFile(archive) as compressed:
                        path.write_bytes(compressed.read(member))
            else:
                data.download(url, path, fetch)
        if data.base.file_digest(path) != expected:
            raise SystemExit(f"{source} 测试分区校验失败")
        if source == "c3-m":
            for texts, _, unit in json.loads(path.read_bytes()):
                for text in texts:
                    yield source, str(unit), text
            continue
        with path.open(encoding="utf-8") as stream:
            for unit, line in enumerate(stream):
                item = json.loads(line)
                if source == "chid":
                    for text in item["content"]:
                        yield source, str(unit), text
                else:
                    text = item["sentence1" if source == "cmnli" else "text"]
                    yield source, data.key(source, text), text


def sample(fetch):
    counts, seen, buckets = Counter(), set(), defaultdict(list)
    for source, unit, line in utterances(fetch):
        for text in data.base.HAN.findall(line):
            if 6 <= len(text) <= 64 and text not in seen:
                seen.add(text)
                buckets[source].append((source, unit, text))
                counts[source, "unique"] += 1
    rows = []
    for source, bucket in buckets.items():
        ranked = sorted(bucket, key=lambda row: data.key("v10", source, row[-1]))
        rows.extend(ranked[:PER_SOURCE])
        counts[source, "sample"] = min(len(ranked), PER_SOURCE)
    return rows, counts


def historical():
    yield from v9.historical()
    for name, (_, expected) in v9.SOURCES.items():
        if data.base.file_digest(v9.WORK / name) != expected:
            raise SystemExit(f"历史输入校验失败 {name}")
    for _, _, line in v9.utterances():
        yield from data.base.HAN.findall(line)


def cases(rows, spans, marks, counts):
    static, requests = v9.cases(rows, spans, marks, counts)
    # Match by the same 4+target window used in the v9 leakage audit. Keep
    # only unambiguous windows when restoring the rest of the original line.
    histories = defaultdict(set)
    for (source, unit, text), (_, selected) in zip(rows, spans, strict=True):
        for a, b in selected:
            if b - a >= 2:
                histories[source, unit, text[a-4:b]].add(text[max(0, a-48):a])
    extra = []
    for stage, event, left, code in requests:
        if stage != "initial-context":
            continue
        options = histories[event.source, event.unit, left[-4:] + event.target]
        if len(options) != 1:
            continue
        context, = options
        if context[-12:] != left:
            raise SystemExit("长短前文不匹配")
        if len(context) > 12:
            # Both engines receive both lengths on exactly the same targets.
            counts[event.source, "long"] += 1
            for label, prefix in (("short", left), ("long", context)):
                item = event._replace(context=prefix, labels=(label,))
                static.append(item)
                extra.append(("history", item, prefix, code))
    return static, requests + extra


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
    WORK.mkdir(parents=True, exist_ok=True)
    rows, counts = sample(fetch)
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
            marks = cached("audit", AUDIT_HASH, lambda: prior.audit(rows, spans, historical()))
            tasks = cases(rows, spans, marks, counts)
        finally:
            sys.path.pop(0)
    digest = data.base.digest(json.dumps(tasks, ensure_ascii=False, separators=(",", ":")).encode())
    print("任务清单 SHA-256", digest, flush=True)
    if digest != TASK_HASH:
        raise SystemExit("任务或注音与锁定版本不符")
    return tasks, counts


RIME = WORK / "rime"
SHARED = RIME / "share"


def tree_digest(directory):
    return data.base.digest("".join(
        f"{path.relative_to(directory)}\t{data.base.file_digest(path)}\n"
        for path in sorted(directory.rglob("*")) if path.is_file()
    ).encode())


def fingerprints(previous, current):
    hashes = prior.fingerprints(previous, current)
    for prefix, (_, _, path) in (("old", previous), ("new", current)):
        for name in ("neural.kbn", "context.kbc", "Context.mlmodelc"):
            asset = path.with_name(name)
            digest = tree_digest(asset) if asset.is_dir() else (
                data.base.file_digest(asset) if asset.exists() else "absent")
            hashes.append((f"{prefix}_{name}", digest))
    for script in ("v8_holdout.py", "v9_holdout.py", "v10_holdout.py", "v10_rime.sh", "v10_rime.cc"):
        hashes.append((script, data.base.file_digest(Path(__file__).with_name(script))))
    for source in SOURCES:
        name = source + "-test.json"
        hashes.append((name, data.base.file_digest(WORK / name)))
    for name in ("thulac.whl", "pypinyin.whl"):
        hashes.append((name, data.base.file_digest(data.WORK / name)))
    for path in ("probe", "dist/lib/librime.1.dylib", "librime.tar.bz2", "deps.tar.bz2", "Squirrel.pkg"):
        hashes.append(("rime/" + path, data.base.file_digest(RIME / path)))
    hashes.append(("rime/share", tree_digest(SHARED)))
    pinned = {
        "rime/share": "311b835842064953f3725eb45405d55a77b5d3ed77f7cdae64bae819f398c87d",
        "rime/dist/lib/librime.1.dylib": "fd89396353ba8b6207a006232866a2d49ccd38646560c6a18f1df886de761993",
    }
    if not pinned.items() <= dict(hashes).items():
        raise SystemExit("Rime 引擎或方案资源与冻结版本不符")
    return hashes


def rime_lookup(codes):
    codes = list(dict.fromkeys(codes))
    with TemporaryDirectory(dir=RIME) as tmp:
        local = Path(tmp)
        (local / "default.custom.yaml").write_text(
            'patch:\n  schema_list:\n    - schema: luna_pinyin_simp\n  "menu/page_size": 9\n')
        (local / "luna_pinyin_simp.custom.yaml").write_text(
            'patch:\n  "translator/enable_user_dict": false\n')
        result = subprocess.run([RIME / "probe", SHARED, local], check=True, encoding="utf-8",
                                input="".join(code + "\n" for code in codes), stdout=subprocess.PIPE)
        config = (local / "build/luna_pinyin_simp.schema.yaml").read_text()
        if "enable_user_dict: false" not in config or any(local.glob("*.userdb")):
            raise SystemExit("Rime 用户词典未禁用")
    slots = [line.split("\t") for line in result.stdout.splitlines()]
    if len(slots) != len(codes) or any(len(row) != 9 for row in slots):
        raise SystemExit("Rime 输出条数或位置不匹配")
    return dict(zip(codes, slots, strict=True))


def coverage(counts):
    fields = ("unique", "sample", "history", "train", "tail", "windows", "window_history",
              "window_train", "repeat", "unreadable", "intents", "single", "extend", "complete", "long")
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
        return tail, dict(zip(pairs, converted, strict=True))

    with ThreadPoolExecutor(max_workers=3) as pool:
        rime_job = pool.submit(rime_lookup, [code for left, code in pairs if left == "-"])
        (before, old), (after, new) = pool.map(predict, (previous, current))
        rime = rime_job.result()

    groups, reference, history, changes = (defaultdict(list) for _ in range(4))
    details, costs = {}, []
    for event in static:
        a, b = before[event.context], after[event.context]
        blind.aggregate(groups, "static", event, list(event.labels), a, b)
        if event.labels == ("long",):
            for version, result in (("old", before), ("new", after)):
                blind.aggregate(history, "static", event, [version],
                                result[event.context[-12:]], result[event.context])
    for stage, event, left, code in requests:
        a, b = old[left, code], new[left, code]
        blind.aggregate(groups, stage, event, list(event.labels), a, b)
        if left == "-":
            blind.aggregate(reference, stage, event, list(event.labels), rime[code], b + [""] * (9 - len(b)))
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
    if details:
        raise SystemExit("全拼与首字母配对数量不符")
    return groups, reference, history, changes, costs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare", action="store_true")
    mode.add_argument("--baseline-dir", type=Path)
    parser.add_argument("--fetch", action="store_true")
    parser.add_argument("--tool", type=Path, default=ROOT / ".build/release/keyboard-tool")
    parser.add_argument("--index", type=Path, default=ROOT / "build/pinyin.kbd")
    parser.add_argument("--model", type=Path)
    parser.add_argument("--output", type=Path, default=WORK / "report")
    args = parser.parse_args()
    tasks, counts = prepare(args.fetch)
    for row in coverage(counts):
        print(*row, sep="\t")
    if args.prepare:
        return
    if args.output.exists() and any(args.output.iterdir()):
        parser.error("评测目录已含文件，拒绝覆盖")
    old = args.baseline_dir
    previous = old / "keyboard-tool", old / "pinyin.kbd", old / "contexts.kbl"
    current = args.tool, args.index, args.model or args.index.with_name("contexts.kbl")
    before = fingerprints(previous, current)
    args.output.mkdir(parents=True, exist_ok=True)
    hashes = [("tasks", TASK_HASH), ("rows", ROW_HASH), ("windows", WINDOW_HASH), ("audit", AUDIT_HASH)]
    v5.write(args.output / "hashes.tsv", hashes + before)
    v5.write(args.output / "coverage.tsv", coverage(counts))
    print("程序和任务已冻结，开始配对回放", flush=True)
    groups, reference, history, changes, costs = compare(previous, current, *tasks)
    if before != fingerprints(previous, current):
        raise SystemExit("评测期间程序、脚本或模型发生变化")
    print("回放完成，计算分层置信区间", flush=True)
    v5.write(args.output / "transitions.tsv", v9.transitions(changes))
    v5.write(args.output / "effort.tsv", effort(costs))
    for name, paired in (("summary", groups), ("rime", reference), ("history", history)):
        rows = ([cell if cell != "" else "NA" for cell in row] for row in holdout.summary(paired))
        path = args.output / (name + ".tsv")
        v5.write(path, rows)
        print(name, "SHA-256", data.base.file_digest(path), flush=True)


if __name__ == "__main__":
    main()
