"""Paired macOS process measurements for two frozen keyboard-tool builds.

Run from the project root. Each directory contains keyboard-tool, pinyin.kbd
and its own complete set of language resources. Process cold start includes
spawn through the first JSON response. The OS file cache is never purged.

The "first" row measures one complete cold reply, the "settle" row the
following 500 ms of idle time, and "warm" rows summary statistics after
32 unreported warmup requests. CPU, energy and hardware counters are per
request except for the idle interval, where they are interval totals.
Memory is an endpoint snapshot and a process-lifetime peak. Page-ins are
interval totals. "NA" marks unavailable counters or undefined latencies.
Only the CLI child is metered. System services, parent and UI are excluded.

"""
import argparse
import ctypes
import json
import math
import os
from pathlib import Path
import select
from statistics import median
import subprocess
import tempfile
from time import perf_counter_ns, sleep
import tty


# Each short prefix also terminates the corresponding long prefix. Keep
# the spelling identical, changing only the available amount of context.
CASES = [
    ("下个月要安排几天时间出差到北京顺便看看朋友所以", "我想去", "bj", "beijing"),
    ("在新手机上想通过无线耳机来收听节目录音需要先", "打开", "ly", "lanya"),
    ("今天准备给产品经理看一下新版本的使用说明请", "发送", "wj", "wenjian"),
    ("我们上周刚刚学完了一门有关软件工程的课程准备", "编写", "dm", "daima"),
    ("朋友说周末有一部新上映的电影值得推荐想去", "电影院", "kp", "kanpian"),
    ("上次开会说要优化我们的数据处理系统首先需要", "连接", "fwq", "fuwuqi"),
    ("新买的电脑需要从设置里选择适合中文打字的工具然后", "安装", "srf", "shurufa"),
    ("准备从外地回家看望家人因为想连夜坐火车所以先", "购买", "hcp", "huochepiao"),
    ("这次旅行会去上海参观展会和同事一起吃饭需要提前", "预订", "jd", "jiudian"),
    ("下周团队组织年会需要确定一下所有同事都能到的", "时间", "dd", "didian"),
    ("学校的图书馆最近引进了一批关于人工智能的教材帮助学生", "学习", "jsj", "jisuanji"),
    ("为了解决屏幕上显示的连接失败错误我们先检查一下", "网络", "sz", "shezhi"),
    ("天气预报说今天下午可能会下雨出门之前记得", "带上", "ys", "yusan"),
    ("这次项目已经通过所有内部测试计划今天下午开始", "发布", "xbb", "xinbanben"),
    ("他们计划明年在上海合作成立一家新的科技公司需要准备", "注册", "zh", "zhanghao"),
    ("昨天和朋友约好了周末一起吃饭刚好想问一下他", "喜欢", "sm", "shenme")
]


def workloads(include_medium=False):
    for kind, group in (("initials", 2), ("next", None), ("full", 3)):
        for size in (("short", "medium", "long") if include_medium else ("short", "long")):
            lines = []
            for case in CASES:
                left = (case[0] if size == "long" else "") + case[1]
                if size == "medium":
                    left = (case[0] + case[1])[-8:]
                assert (len(left) > 12) == (size == "long")
                spelling = "-" if group is None else case[group]
                lines.append(f"{left}\t{spelling}\n".encode())
            yield f"{kind}-{size}", lines


def meter(folder):
    library = Path(folder) / "usage.dylib"
    subprocess.run(["xcrun", "clang", "-O2", "-dynamiclib", Path(__file__).with_suffix(".c"),
                    "-o", library], check=True)
    read = ctypes.CDLL(str(library)).read_resources
    read.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint64)]
    read.restype = ctypes.c_int

    def snapshot(pid):
        values = (ctypes.c_uint64 * 8)()
        error = read(pid, values)
        if error:
            raise OSError(error, os.strerror(error))
        return list(values)
    return snapshot


def metrics(times, end, start):
    times.sort()
    n = len(times)
    cpu, cycles, insns, energy, _, _, _, pageins = (b - a for a, b in zip(start, end))
    # Use nearest-rank percentiles. Missing hardware counters must never
    # masquerade as evidence of zero resource consumption.
    if min(cpu, cycles, insns, energy, pageins) < 0:
        raise RuntimeError("non-monotonic process counters")
    return [
        n, sum(times) / (n * 1000),
        *(times[math.ceil(n * p) - 1] / 1000 for p in (.5, .95, .99)),
        cpu / (n * 1000), cycles / n if end[1] else None, insns / n if end[2] else None,
        energy / (n * 1000) if end[3] else None,
        *(x / 1048576 for x in end[4:7]), pageins
    ]


def measure(directory, lines, repetitions, snapshot):
    command = [directory / "keyboard-tool", "associate", directory / "pinyin.kbd",
               directory / "contexts.kbl"]
    # Swift's print uses a block buffer with stdout redirected to a pipe.
    # A raw PTY only for stdout gives exactly one line per round trip.
    master, slave = os.openpty()
    tty.setraw(slave)
    with os.fdopen(master, "rb") as output, os.fdopen(slave, "wb") as terminal:
        launch = perf_counter_ns()
        with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=terminal, bufsize=0) as proc:
            terminal.close()

            def request(line, origin=None):
                if origin is None:
                    origin = perf_counter_ns()
                if proc.stdin.write(line) != len(line):
                    raise RuntimeError("short request write")
                if not select.select([output], [], [], 30)[0]:
                    proc.kill()
                    raise TimeoutError(command)
                response = output.readline()
                duration = perf_counter_ns() - origin
                if not response.endswith(b"\n") or not isinstance(json.loads(response), list):
                    raise RuntimeError("invalid response")
                return duration

            cold = request(lines[0], launch)
            first = snapshot(proc.pid)
            # Account for work that may continue after the first reply,
            # such as an asynchronous Core ML projection load.
            sleep(.5)
            settled = snapshot(proc.pid)
            for line in lines * 2:
                request(line)
            warm = snapshot(proc.pid)
            times = [request(line) for line in lines * repetitions]
            end = snapshot(proc.pid)
            proc.stdin.close()
            if proc.wait(timeout=10) != 0:
                raise RuntimeError(command)
    startup = metrics([cold], first, [0] * len(first))
    # Additional 500 ms interval: real counter deltas only, no request latency.
    background = metrics([0], settled, first)
    background[:5] = [0, None, None, None, None]
    return {"first": startup, "settle": background, "warm": metrics(times, end, warm)}


HEADER = ["workload", "build", "round", "phase", "requests", "mean_us", "p50_us", "p95_us", "p99_us",
          "cpu_us", "cycles", "instructions", "energy_uj", "resident_mib", "footprint_mib",
          "peak_footprint_mib", "pageins"]


def report(name, build, round_id, phase, values):
    def fmt(x):
        if x is None:
            return "NA"
        return str(x) if isinstance(x, int) else f"{x:.3f}"
    print(name, build, round_id, phase, *map(fmt, values), sep="\t", flush=True)


def benchmark(args, snapshot):
    pair = [(args.old_label, args.baseline_dir), (args.new_label, args.current_dir)]
    print(*HEADER, sep="\t", flush=True)
    for name, lines in workloads(args.include_medium):
        samples = {}
        for turn in range(args.rounds + 1):
            for build, folder in (pair if turn % 2 else reversed(pair)):
                results = measure(folder, lines, args.repetitions, snapshot)
                if not turn:
                    continue
                for phase, values in results.items():
                    samples.setdefault((build, phase), []).append(values)
                    report(name, build, turn, phase, values)
        for (build, phase), values in samples.items():
            summary = [None if None in col else median(col) for col in zip(*values)]
            report(name, build, "median", phase, summary)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline-dir", type=Path, required=True)
    parser.add_argument("--current-dir", type=Path, required=True)
    parser.add_argument("--old-label", default="v9")
    parser.add_argument("--new-label", default="v10")
    parser.add_argument("--include-medium", action="store_true")
    parser.add_argument("--rounds", type=int, default=9)
    parser.add_argument("--repetitions", type=int, default=100)
    args = parser.parse_args()
    if min(args.rounds, args.repetitions) < 1:
        parser.error("rounds and repetitions must be positive")
    with tempfile.TemporaryDirectory() as tmp:
        benchmark(args, meter(tmp))
