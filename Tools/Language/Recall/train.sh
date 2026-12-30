#!/bin/bash
# Run at the repository root after make app. Never modifies deployed models.
set -euo pipefail
dir=Tools/Language/Recall
work=${1:-build/recall}
resources=${2:-build}
python=${PYTHON:-python3}
mkdir -p "$work"
"$python" -B "$dir/positions.py" >"$work/positions.tsv"
check_digest() {
    printf '%s  %s\n' "$1" "$2" | shasum -a 256 -c -
}
check_digest ec21119221d316e83f07600bf9eb8f890deb70d7fb240d65dc5fb946379be773 "$work/positions.tsv"
check_digest 816c7020b7d2f759bad7977a78408b3c0e18dd6cc303f748a8fb1204330ed63d Data/pinyin.tsv
check_digest 57cb9018b86834451ad045d4517c4d5aa5eee7e0dfe16613d5266aa63ba5b582 Data/Language/conversation.tsv
clang++ -O3 -std=c++17 Tools/Language/topics.cpp -o "$work/segment"
clang++ -O3 -std=c++17 "$dir/count.cpp" -o "$work/count"
"$work/segment" --segment build/v4/input/zh.txt Data/pinyin.tsv Data/Language/conversation.tsv >"$work/segmented"
gzip -dc build/association/source/lccc_base_train.jsonl.gz | \
    "$work/count" "$work/segmented" Data/pinyin.tsv Data/Language/conversation.tsv >"$work/recall.kby"
check_digest 75bd2d54e3cde059ca7ddfa0857628759170a0ac1123cf8ab2a5f52e9ec4426a "$work/recall.kby"
xcrun swiftc -O -whole-module-optimization -I .build/release .build/release/KeyboardCore.o \
    Sources/KeyboardPinyin/*.swift "$dir/main.swift" -o "$work/collect"
"$work/collect" "$resources" "$work/recall.kby" <"$work/positions.tsv" >"$work/train.bin"
"$python" -B "$dir/train.py" "$work" "$resources/fusion.kbf"
shasum -a 256 "$work/fusion.kbf"
