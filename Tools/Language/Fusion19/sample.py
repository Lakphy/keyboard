"""Interleave both v13 verified training streams, deterministic and independent of the test data."""
from hashlib import sha256
import sys
lines = sorted(sys.stdin, key=lambda line: sha256(line.encode()).digest())
sys.stdout.writelines(lines)
