"""Interleave three frozen Release builds and check the two v26 traces first.

From the repo root, provide model and module directories. The older v19
modules only need KeyboardCore and KeyboardPinyin. Each build must be
compiled for the local Swift toolchain. See Docs/Performance-v26.md.
"""
import argparse
from collections import defaultdict
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


def build(directory, binary, personal):
    modules = ["KeyboardCore", "KeyboardPinyin"]
    if personal:
        modules.append("KeyboardEnglish")
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-O", "-I", directory,
                    *(["-D", "PERSONAL"] if personal else []),
                    *(directory / (name + ".o") for name in modules),
                    Path(__file__).with_suffix(".swift"), "-o", binary], check=True)


def run(args, temp):
    arms = ["v19", "v26", "optimized"]
    for arm in arms:
        build(getattr(args, arm), temp / arm, arm != "v19")

    def collect(arm, mode, count):
        return subprocess.check_output([temp / arm, args.model, mode, str(count)],
                                       env=dict(os.environ, SWIFT_DETERMINISTIC_HASHING="1"))

    modes = ["off", "learned"]
    for mode in modes:
        base = collect("v26", mode, 0)
        if not base or base != collect("optimized", mode, 0):
            raise SystemExit(f"{mode}: candidate trace mismatch")
        print(mode, len(base.splitlines()), "trace rows matched", file=sys.stderr)

    results = defaultdict(list)
    for r in range(3):
        for j, arm in enumerate(arms[r:] + arms[:r]):
            for mode in modes[::1 if (r+j) % 2 == 0 else -1]:
                print("pass", r + 1, arm, mode, file=sys.stderr)
                for row in collect(arm, mode, args.cycles).splitlines():
                    metric, value = row.split(b"\t")
                    results[mode, metric.decode(), arm].append(int(value))
    print("mode", "operation", "build", "n", "p50_us", "p95_us", "p99_us", "max_us", sep="\t")
    for scheme in sorted({(mode, metric) for mode, metric, _ in results}):
        for arm in arms[1:] if scheme[1] == "english" else arms:
            values = sorted(results[(*scheme, arm)])
            if not values or len(values) != len(results[(*scheme, "v26")]):
                raise SystemExit(f"Inconsistent sample counts: {scheme} {arm}")
            q = [values[(len(values)*p + 99)//100 - 1]/1000 for p in (50, 95, 99, 100)]
            print(*scheme, arm, len(values), *(f"{v:.3f}" for v in q), sep="\t")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("model", "v19", "v26", "optimized"):
        parser.add_argument(name, type=Path)
    parser.add_argument("--cycles", type=int, default=32)
    args = parser.parse_args()
    if args.cycles < 1:
        parser.error("--cycles must be positive")
    with TemporaryDirectory() as directory:
        run(args, Path(directory))
