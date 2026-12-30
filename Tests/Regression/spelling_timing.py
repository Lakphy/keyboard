"""Alternate two Release builds of spelling_latency.swift. Run from the repository root."""
import argparse
import csv
from pathlib import Path
from statistics import median
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--old-modules', required=True, type=Path)
    parser.add_argument('--old-data', required=True, type=Path)
    parser.add_argument('--new-modules', default=Path('.build/release'), type=Path)
    parser.add_argument('--new-data', default=Path('build'), type=Path)
    parser.add_argument('--with-long-context', action='store_true')
    parser.add_argument('--baseline-has-context', action='store_true')
    args = parser.parse_args()
    versions = [('before', args.old_modules, args.old_data), ('after', args.new_modules, args.new_data)]
    with tempfile.TemporaryDirectory() as directory:
        out = csv.writer(sys.stdout, delimiter='\t', lineterminator='\n')
        out.writerow(('mode', 'build', 'round', 'n', 'p50_us', 'p95_us', 'p99_us'))
        for build, modules, _ in versions:
            flags = ['-D', 'LONG_TRIAL'] if args.with_long_context else []
            if flags and (build == 'after' or args.baseline_has_context):
                flags += ['-D', 'CONTEXT_MODEL']
            subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-O', *flags, '-I', modules,
                            modules/'KeyboardCore.o', modules/'KeyboardPinyin.o',
                            Path(__file__).with_name('spelling_latency.swift'), '-o',
                            Path(directory)/build], check=True)
        results = {}
        for i in range(10):
            for build, _, data in (versions if i % 2 else reversed(versions)):
                rows = subprocess.check_output([Path(directory)/build, data], text=True).splitlines()
                for mode, n, *values in csv.reader(rows, delimiter='\t'):
                    if i:
                        out.writerow([mode, build, i, n, *values])
                        results.setdefault((mode, build, n), []).append(list(map(float, values)))
        for (mode, build, n), rows in sorted(results.items()):
            assert len(rows) == 9 and all(len(row) == 3 for row in rows)
            out.writerow([mode, build, 'median', n, *map(median, zip(*rows))])


if __name__ == '__main__':
    main()
