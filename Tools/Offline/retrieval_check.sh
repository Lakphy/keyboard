#!/bin/bash
# Rebuild the two retrieval tables from pinned source streams outside the project.
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
files="$root/OfflineData/files/build"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/keyboard-retrieval.XXXXXXXX")
trap 'rm -r "$tmp"' EXIT
cd "$tmp"
mkdir -p Tools build/{v4,association/source,v19/expanded}
cp -R "$root/Tools/Language" Tools/
ln -s "$root/Data" Data
ln -s "$files/v4/input" build/v4/input
chat=build/association/source/lccc_base_train.jsonl.gz
ln -s "$files/association/source/lccc_base_train.jsonl.gz" "$chat"
for domain in ai comp emo film program tech; do
    ln -s "$files/v19/expanded/$domain.prefix" build/v19/expanded/
done

export KEYBOARD_OFFLINE=1
Tools/Language/Expanded/train.sh
cmp build/v19/expanded/expanded.kbx Data/Language/expanded.kbx
echo "OK expanded.kbx"

clang++ -std=c++17 -O3 Tools/Language/topics.cpp -o segment
clang++ -std=c++17 -O3 Tools/Language/Recall/count.cpp -o count
./segment --segment build/v4/input/zh.txt Data/pinyin.tsv Data/Language/conversation.tsv >segments
gzip -dc "$chat" | ./count segments Data/pinyin.tsv Data/Language/conversation.tsv >recall.kby
cmp recall.kby Data/Language/recall.kby
echo "OK recall.kby"
