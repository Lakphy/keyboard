#!/bin/bash
# From the project root, after make app and preparation of the public streams.
set -euo pipefail
dir=Tools/Language/ContinuationFusion
work=${1:-build/continuation-fusion}
resources=${2:-build}
python=${PYTHON:-python3}
mkdir -p "$work"
xcrun swiftc -O -whole-module-optimization -I .build/release .build/release/KeyboardCore.o \
    Sources/KeyboardPinyin/*.swift "$dir/main.swift" -o "$work/extract"
"$python" -B "$dir/positions.py" > "$work/train.tsv"
"$work/extract" "$resources" < "$work/train.tsv" > "$work/train.bin"
"$python" -B "$dir/train.py" "$work"
shasum -a 256 "$work/fusion.kbf"
