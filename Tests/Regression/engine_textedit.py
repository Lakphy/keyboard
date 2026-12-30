"""Summarize the dedicated TextEdit trial. Do not log text returned by the host."""
import argparse
import csv
import math
from pathlib import Path


def trials(path):
    with path.open() as stream:
        yield from csv.DictReader(stream, delimiter='\t')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('old', type=Path)
    parser.add_argument('paired', type=Path)
    parser.add_argument('installed', type=Path, nargs='?')
    parser.add_argument('--old-label', default='v9')
    parser.add_argument('--new-label', default='v10')
    args = parser.parse_args()
    labels = {'v9': args.old_label, 'v10': args.new_label}
    data = list(trials(args.old)) + list(trials(args.paired))
    builds = ['v9', 'apple', 'v10']
    if args.installed:
        builds.append('installed')
        data += list(trials(args.installed))
    print('build\taction\tn\tp50_ms\tp95_ms\tp99_ms\tmax_ms\ttop1_hits')
    for build in builds:
        rows = [r for r in data if r['side'] == build]
        active = [r for r in rows if r['round'] in ('1', '2') and r['metric'] != 'top1']
        assert len(active) == 182 and all(r['status'] == 'ok' for r in active)
        for action in ('first', 'next', 'commit', 'all'):
            times = sorted(float(r['ms']) for r in active if action in ('all', r['metric']))
            n = len(times)
            print(labels.get(build, build), action, n, *(f'{times[math.ceil(n * f) - 1]:.3f}' for f in (.5, .95, .99, 1)),
                  'NA', sep='\t')
        outcomes = [r for r in rows if r['metric'] == 'top1' and r['round'] in ('1', '3')]
        assert len({r['phrase'] for r in outcomes}) == len(outcomes) == (8 if build == 'v9' else 24)
        print(labels.get(build, build), 'top1', len(outcomes), 'NA', 'NA', 'NA', 'NA',
              sum(r['status'] == 'ok' for r in outcomes), sep='\t')


if __name__ == '__main__':
    main()
