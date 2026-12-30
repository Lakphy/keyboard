"""Fit the expanded list scorer. The v12 baseline retains the original training defaults."""
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ContinuationFusion.train import SCALE, fit

if __name__ == '__main__':
    scale = np.r_[SCALE, np.array([4,4,4,4,4,4,4,4, 4,20,12,3,16,24,32,48], dtype='f4')]
    output = Path(sys.argv[1]) / 'fusion.kbf'
    baseline = Path(sys.argv[2]).read_bytes()
    if baseline[:4] == b'KBF3' and len(baseline) == 5388:
        baseline = b'KBF1' + baseline[-545*4:]
    if len(baseline) != 2184 or baseline[:4] != b'KBF1':
        raise ValueError('Expected the general KBF1 scorer or an existing KBF3 ensemble')
    fit(output.parent, scale, 24, b'KBF2')
    output.write_bytes(b'KBF3' + output.read_bytes()[4:] + baseline[4:])
