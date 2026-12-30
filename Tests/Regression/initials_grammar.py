"""Local KBA2 ablation on historical v8, v9, v10 and v12 initials.

Uses the existing verified caches and one release CLI for all three arms.
Never writes examples or predictions. These are development diagnostics.
"""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory

import v8_holdout
import v9_holdout
import v10_holdout
import v12_holdout

KBA1 = 'cfb585fd897fe49bb4d57a219e2b46b121aebfc56b885f6bcf23f6b76bcd4fca'
KBA2 = '05646a137a9d5dd22205931d22e81262180fb04b8ee419a5cdfcb7bc32a022a0'


def tasks():
    for version, suite in [(8, v8_holdout), (9, v9_holdout), (10, v10_holdout), (12, v12_holdout)]:
        requests = (suite.prepare() if version == 12 else suite.prepare(False))[0][1]
        for mode, event, context, code in requests:
            if mode == 'initial-context':
                yield version, event.source, event.target, context, code, event.unseen


def evaluate(tool, lexicon, models, request):
    output = subprocess.check_output([tool, 'check-correction', lexicon, models / 'contexts.kbl'],
                                     input=request, text=True)
    return [json.loads(line)[1] for line in output.splitlines()]


def compare(rows, runs, name, indices):
    print(name, len(indices), flush=True)
    for size in (1, 5, 9):
        hits = [[rows[i][2] in candidates[i][:size] for i in indices] for candidates in runs]
        wins = sum(b and not a for a, b in zip(hits[0], hits[-1], strict=True))
        losses = sum(a and not b for a, b in zip(hits[0], hits[-1], strict=True))
        print(f'Top{size}    KBA1 {sum(hits[0])}    no pair scores {sum(hits[1])}    '
              f'KBA2 {sum(hits[-1])}    wins {wins}    losses {losses}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('tool', type=Path)
    parser.add_argument('lexicon', type=Path)
    parser.add_argument('models', type=Path)
    args = parser.parse_args()
    current = (args.models / 'domains.kba').read_bytes()
    if hashlib.sha256(current).hexdigest() != KBA2:
        raise SystemExit('Expected the v13 KBA2 resource')
    size = 26_335_934
    legacy = b'KBA1' + current[4:size]
    if hashlib.sha256(legacy).hexdigest() != KBA1:
        raise SystemExit('Unexpected KBA1 prefix')
    count = struct.unpack_from('<I', current, size + 4)[0]
    muted = current[:-count] + bytes(count)

    rows = list(tasks())
    if len(rows) != 36_192:
        raise SystemExit('Historical task count mismatch')
    request = ''.join(f'{left}\t{code}\n' for _, _, _, left, code, _ in rows)
    runs = []
    with TemporaryDirectory() as temp:
        root = Path(temp)
        for src in args.models.iterdir():
            if src.name != 'domains.kba' and src.suffix in {'.mlmodelc', '.kbl', '.kbt', '.kbw',
                                                          '.kbs', '.kbr', '.kbn', '.kbc', '.kbf'}:
                (root / src.name).symlink_to(src.resolve())
        for variant in [legacy, muted, current]:
            (root / 'domains.kba').write_bytes(variant)
            predictions = evaluate(args.tool, args.lexicon, root, request)
            if len(predictions) != len(rows):
                raise SystemExit('Incomplete replay')
            runs.append(predictions)
    compare(rows, runs, 'All', range(len(rows)))
    compare(rows, runs, 'Unseen4', [i for i, r in enumerate(rows) if r[5]])
    compare(rows, runs, 'Dialogue', [i for i, r in enumerate(rows) if r[1] in
                                    {'tv', 'phone', 'duconv', 'dulemon'}])
    for version in (8, 9, 10, 12):
        compare(rows, runs, f'v{version}', [i for i, r in enumerate(rows) if r[0] == version])


if __name__ == '__main__':
    main()
