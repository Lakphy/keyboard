"""Time both frozen engines after the same public-dictionary learning workload."""
import argparse
import csv
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--old-modules', type=Path, default=Path('build/v13/old'))
    parser.add_argument('--new-modules', type=Path, default=Path('.build/release'))
    parser.add_argument('--baseline-dir', type=Path, default=Path('build/v12/frozen'))
    parser.add_argument('--current-dir', type=Path, default=Path('build/v13/frozen'))
    parser.add_argument('--old-label', default='v12')
    parser.add_argument('--new-label', default='v13')
    parser.add_argument('--rounds', type=int, default=7)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error('rounds must be positive')
    if args.old_label == args.new_label or not all(v.isalnum() for v in (args.old_label, args.new_label)):
        parser.error('expected two different alphanumeric build labels')
    builds = [(args.old_label, args.old_modules, args.baseline_dir),
              (args.new_label, args.new_modules, args.current_dir)]
    with TemporaryDirectory() as tmp:
        out = csv.writer(sys.stdout, delimiter='\t', lineterminator='\n')
        out.writerow(('mode', 'build', 'round', 'n', 'p50_us', 'p95_us', 'p99_us'))
        for build, modules, _ in builds:
            subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-O', '-I', modules,
                            modules/'KeyboardCore.o', modules/'KeyboardPinyin.o',
                            Path(__file__).with_suffix('.swift'), '-o', Path(tmp)/build], check=True)
        results = {}
        for turn in range(args.rounds+1):
            for build, _, folder in (builds if turn % 2 else reversed(builds)):
                command = [Path(tmp)/build, folder, 'Data/pinyin.tsv']
                rows = subprocess.check_output(command, text=True).splitlines()
                for mode, n, *values in csv.reader(rows, delimiter='\t'):
                    if turn:
                        out.writerow([mode, build, turn, n, *values])
                        results.setdefault((mode, build, n), []).append(list(map(float, values)))
        assert len(results) == 6
        for (mode, build, n), rows in sorted(results.items()):
            assert len(rows) == args.rounds and all(len(row) == 3 for row in rows)
            out.writerow([mode, build, 'median', n, *map(median, zip(*rows))])


if __name__ == '__main__':
    main()
