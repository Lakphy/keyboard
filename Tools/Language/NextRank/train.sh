#!/bin/bash
# From the repository root, after preparing the same inputs as topics.py.
set -euo pipefail
tool=Tools/Language/NextRank
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
swiftc -O -whole-module-optimization -module-name KeyboardCore \
    -emit-module -emit-module-path "$stage/KeyboardCore.swiftmodule" \
    -emit-object Sources/KeyboardCore/*.swift -o "$stage/KeyboardCore.o"
swiftc -O -whole-module-optimization -I "$stage" "$stage/KeyboardCore.o" \
    Sources/KeyboardPinyin/*.swift "$tool/main.swift" -o "$stage/fit"
python3 -B "$tool/samples.py" | "$stage/fit"
