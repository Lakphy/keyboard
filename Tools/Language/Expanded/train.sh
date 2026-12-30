#!/bin/bash
# Run from the repository root. Leaves production resources untouched.
set -euo pipefail
root=$PWD
src="$root/Tools/Language/Expanded"
dir="$root/build/v19/expanded"
python=${PYTHON:-python3}
mkdir -p "$dir"
"$python" -B "$src/industry.py" "$@"
verify() {
    printf '%s  %s\n' "$1" "$2" | shasum -a 256 -c -
}
verify dc523607f8305df3bf0203741d063f80863e1ae8adfc7e71ae5faf64f32940f8 "$dir/industry.txt"
verify 2162e0ed923fba62329cabf7e1493fbe59248afc94a62508e4abdea61e624627 build/association/source/lccc_base_train.jsonl.gz
verify f1e667b167fca92370ffde7d3c2a03830b32413bba1ebcec20d7ad5cf718b7f0 build/v4/input/zh.txt
verify 816c7020b7d2f759bad7977a78408b3c0e18dd6cc303f748a8fb1204330ed63d Data/pinyin.tsv
verify 57cb9018b86834451ad045d4517c4d5aa5eee7e0dfe16613d5266aa63ba5b582 Data/Language/conversation.tsv
verify 3eda5e292c72a25e633b67c5797517584be45839fcc4843e85e239bc92b5ccc1 Data/Language/spoken.tsv
verify 8d563d1e1ba64b8007e5dc0d35ba5cff32049550d098042c132d26373a885188 Data/Language/initials.tsv

scratch=$(mktemp -d "$dir/work.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
clang++ -std=c++17 -O3 "$src/events.cpp" -o "$scratch/events"
clang++ -std=c++17 -O3 "$src/memory.cpp" -o "$scratch/memory"
cd "$scratch"
gzip -dc "$root/build/association/source/lccc_base_train.jsonl.gz" | \
    ./events "$root/build/v4/input/zh.txt" "$dir/industry.txt" "$root/Data/pinyin.tsv" \
    "$root/Data/Language/conversation.tsv" "$root/Data/Language/spoken.tsv" "$root/Data/Language/initials.tsv"
./memory >expanded.kbx
verify 9287a8393bf272d18fbcdcef46a63829e860a326367efce6dcac07eb31de5247 expanded.kbx
mv expanded.kbx "$dir/"
