"""Alternate Release builds on the same host. Record each quantile in microseconds."""
import argparse
from pathlib import Path
import re
from statistics import median
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline-dir", type=Path, required=True)
    parser.add_argument("--tool", type=Path, default=Path(".build/release/keyboard-tool"))
    parser.add_argument("--index", type=Path, default=Path("build/pinyin.kbd"))
    args = parser.parse_args()
    previous = args.baseline_dir
    builds = [("before", previous / "keyboard-tool", previous / "pinyin.kbd"), ("after", args.tool, args.index)]
    print("mode\tbuild\tround\tp50_us\tp95_us\tp99_us")
    for mode in ("bench", "bench-context", "bench-next", "bench-personal"):
        samples = {name: [] for name, _, _ in builds}
        for i in range(10):
            for name, tool, index in (builds if i % 2 else reversed(builds)):
                output = subprocess.check_output([tool, mode, index], text=True)
                values = [float(x) * 1000 for x in re.findall(r"P\d+ (\d+\.\d+) ms", output)]
                if len(values) != 3 or "4560 次查询" not in output:
                    raise ValueError(output)
                if i:  # Skip the paired warmup.
                    samples[name].append(values)
                    print(mode, name, i, *(f"{v:.2f}" for v in values), sep="\t", flush=True)
        for name, rows in samples.items():
            print(mode, name, "median", *(f"{median(col):.2f}" for col in zip(*rows)), sep="\t", flush=True)


if __name__ == "__main__":
    main()
