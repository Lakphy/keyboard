"""Strict scoring for LatencyProbe.swift. Never trim, pool or discard failed events.

Usage: python3 -B Tests/Regression/latency_score.py run.tsv paired --errors run.err
Exit 0 means all applicable gates passed, 1 means a missed gate, 2 means invalid data.
Use --compare BEFORE.tsv to compare only the keyboard observations at matching
round numbers (e.g. the first two paired rounds against a two-round baseline).
"""

import argparse
import math
import sys
from collections import defaultdict
from pathlib import Path

WORDS = ("nihao", "kaixin", "jsj", "pingguogs", "beijingdx", "zhongwenshuruf",
         "jintiantianqihenhao", "woxihuanchipingguo")
METRICS = ("letters", "first", "next", "commit", "appear", "expand", "collapse", "burst", "interval")
MODES = {
    "paired": (("apple", "keyboard"), 6),
    "pilot": (("apple", "keyboard"), 1),
    "baseline": (("keyboard",), 2),
    "probe": (("keyboard",), 1),
}
HEADER = "round\tside\tphrase\tmetric\tindex\tms\tstatus\n"


def manifest(round_number):
    offset = (round_number - 1) % len(WORDS)
    for word in WORDS[offset:] + WORDS[:offset]:
        for i in range(len(word)):
            yield word, "first" if not i else "next", i
        yield word, "commit", len(word)
    for word in ("shi", "nihao", "kaixin"):
        for metric in ("appear", "expand", "collapse"):
            yield word, metric, 0
    for word in WORDS[-2:]:
        for metric in ("burst", "interval"):
            yield word, metric, len(word)


def expected_rows(mode):
    sides, rounds = MODES[mode]
    for number in range(1, rounds + 1):
        for side in (sides if number % 2 else sides[::-1]):
            for word, metric, index in manifest(number):
                yield str(number), side, word, metric, str(index)


def read_run(path, mode, errors=None):
    """Reject an invalid run in full, including a truncated final line."""
    if errors is not None and (not errors.is_file() or errors.stat().st_size):
        raise ValueError("missing or nonempty error log")
    series = defaultdict(list)
    with path.open(encoding="utf-8") as stream:
        if stream.readline() != HEADER:
            raise ValueError("missing or invalid TSV header")
        for line_number, expected in enumerate(expected_rows(mode), 2):
            line = stream.readline()
            if not line.endswith("\n"):
                raise ValueError(f"missing or truncated row {line_number}")
            fields = line[:-1].split("\t")
            if len(fields) != 7 or tuple(fields[:5]) != expected:
                raise ValueError(f"unexpected event or order at row {line_number}")
            if fields[6] != "ok":
                raise ValueError(f"measurement failed at row {line_number}")
            try:
                elapsed = float(fields[5])
            except ValueError:
                raise ValueError(f"invalid latency at row {line_number}") from None
            if not math.isfinite(elapsed) or not 0 < elapsed < 1000:
                raise ValueError(f"out-of-range latency at row {line_number}")
            number, side, _, metric, _ = expected
            series[side, int(number), metric].append(elapsed)
            if metric in ("first", "next"):
                series[side, int(number), "letters"].append(elapsed)
        if stream.read(1):
            raise ValueError("unexpected trailing data")
    return series


def percentiles(values):
    ordered = sorted(values)
    return tuple(ordered[(len(ordered) * p + 99) // 100 - 1] for p in (50, 95, 99, 100))


def summarize(groups, rounds):
    columns = [label + "_" + stat for label, _, _ in groups for stat in ("p50", "p95", "p99", "max")]
    print("round", "metric", "n", *columns, "passed", sep="\t")
    failed = []
    for number in range(rounds + 1):
        selected = (number,) if number else range(1, rounds + 1)
        for metric in METRICS if not number else ("letters",):
            values = [[v for r in selected for v in series[side, r, metric]]
                      for _, series, side in groups]
            scores = [percentiles(v) for v in values]
            result = "-"
            if len(groups) == 2 and metric != "interval":
                # Strictly faster at p50/p95 and also p99 for pooled letters.
                # Use unrounded observations. The burst injection interval is
                # reported for context only, as in the original protocol.
                count = 3 if not number and metric == "letters" else 2
                win = all(scores[1][i] < scores[0][i] for i in range(count))
                result = "yes" if win else "NO"
                if not win:
                    failed.append((number, metric))
            print(number or "all", metric, len(values[0]),
                  *(f"{v:.3f}" for row in scores for v in row), result, sep="\t")
    if failed:
        print("Missed gates:", failed, file=sys.stderr)
        return 1
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file", type=Path)
    parser.add_argument("mode", nargs="?", choices=MODES, default="paired")
    parser.add_argument("--errors", type=Path, help="require the probe's stderr file to exist and be empty")
    parser.add_argument("--compare", type=Path, help="earlier run for a keyboard-only comparison")
    parser.add_argument("--compare-mode", choices=MODES, help="earlier run's mode, defaults to the current mode")
    parser.add_argument("--compare-errors", type=Path, help="earlier run's stderr file")
    args = parser.parse_args()
    if not args.compare and (args.compare_mode or args.compare_errors):
        parser.error("--compare-mode and --compare-errors require --compare")
    sides, rounds = MODES[args.mode]
    try:
        current = read_run(args.file, args.mode, args.errors)
        if args.compare:
            old_mode = args.compare_mode or args.mode
            previous = read_run(args.compare, old_mode, args.compare_errors)
            rounds = min(rounds, MODES[old_mode][1])
            groups = [("before", previous, "keyboard"), ("after", current, "keyboard")]
        else:
            groups = [(side, current, side) for side in sides]
    except (OSError, ValueError) as error:
        parser.error(str(error))
    return summarize(groups, rounds)


if __name__ == "__main__":
    sys.exit(main())
