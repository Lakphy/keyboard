"""Compare complete ordered candidate lists before and after the v10 optimization.

Uses only historical v9 inputs and synthetic prefixes. No answer labels or scoring.
    python3 -B Tests/Regression/v10_parity.py
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
import hashlib
import json
from pathlib import Path
import subprocess
import sys

import v9_holdout as v9


def synthetic():
    # Cover both sides of the long-context boundary and the 48-Hanzi cap.
    for fragment in (
        "项目下周上线今天需要整理需求并安排最后一次评审会议",
        "周末想坐高铁去海边散步提前订好酒店和往返车票",
        "编译工具输出了错误日志需要先检查本地环境和依赖版本",
        "下午开会前记得把共享文件发给负责这个项目的同事",
        "最近天气转凉早上出门别忘了带雨伞和厚一点的外套",
        "今天在超市买了新鲜的水果和蔬菜晚上一起回家做饭",
        "这个输入法可以根据前文和拼音首字母调整中文候选词",
        "图书馆新到一批关于机器学习和自然语言处理的参考书",
    ):
        for size in (13, 16, 24, 32, 47, 48, 49, 64):
            prefix = (fragment * 4)[-size:]
            for code in ("-", "h", "hy", "jh", "js", "xm", "cs", "xg", "sh", "bj", "gz",
                         "kj", "sw", "ly", "fw", "zh", "dd", "zj", "jsj", "shrf", "bej",
                         "kaif", "huiyi", "diama", "xuexi", "jintian", "woxiangqubeijing"):
                yield prefix, code


def requests():
    with redirect_stdout(sys.stderr):
        (events, queries), _ = v9.prepare(False)
    yield "v9-next", [(event.context, "-") for event in events]
    yield "v9-typed", [(context, code) for _, _, context, code in queries]
    yield "synthetic-long", list(synthetic())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline-dir", type=Path, default=v9.ROOT / "build/v10/frozen")
    parser.add_argument("--candidate-dir", type=Path, default=v9.ROOT / "build/v10/installed")
    args = parser.parse_args()
    versions = (args.baseline_dir, args.candidate_dir)
    for directory in versions:
        for asset in ("keyboard-tool", "pinyin.kbd", "contexts.kbl", "neural.kbn", "context.kbc",
                      "Context.mlmodelc/model.espresso.weights"):
            if not (directory / asset).is_file():
                parser.error(f"缺少 {directory / asset}")
    groups = list(requests())
    payload = "".join(f"{context}\t{code}\n" for _, rows in groups for context, code in rows).encode()
    total = sum(len(rows) for _, rows in groups)

    def run(directory):
        # associate exposes all visible texts, including partial prefix candidates.
        out = subprocess.check_output([directory / "keyboard-tool", "associate",
                                       directory / "pinyin.kbd", directory / "contexts.kbl"], input=payload)
        lines = out.splitlines()
        if len(lines) != total:
            raise SystemExit(f"{directory} 输出行数与输入不符")
        return lines

    with ThreadPoolExecutor(max_workers=2) as pool:
        before, after = pool.map(run, versions)
    print("group", "requests", "different", "before_sha256", "after_sha256", sep="\t")
    pos = mismatches = 0
    for name, rows in groups:
        left, right = before[pos:pos+len(rows)], after[pos:pos+len(rows)]
        count = 0
        for a, b in zip(left, right, strict=True):
            old, new = json.loads(a), json.loads(b)
            if any(not isinstance(x, list) or len(x) > 9 or
                   not all(isinstance(w, str) and w for w in x) for x in (old, new)):
                raise SystemExit(f"候选格式错误，行号 {pos + 1}")
            count += old != new
            pos += 1
        mismatches += count
        print(name, len(rows), count, *(hashlib.sha256(b"\n".join(lines)).hexdigest()
                                      for lines in (left, right)), sep="\t")
    print("requests", total, "different", mismatches, file=sys.stderr)
    if mismatches:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
