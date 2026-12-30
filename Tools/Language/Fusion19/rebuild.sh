#!/bin/bash
# Training artifacts are never written directly into Data/Language.
# See Docs/Training-v19.md for required local inputs and teacher preparation.
set -euo pipefail
cd "$(dirname "$0")/../../.."
export PYTHONDONTWRITEBYTECODE=1
python=${PYTHON:-python3}
d=${OUT:-build/v19/rebuild}
q=${TEACHER:-build/v19/qwen/runtime}
bin=.build/release
t=Tools/Language
[ -x "$q/score" ] && [ -s "$q/model.gguf" ] || { echo "Prepare the offline teacher first" >&2; exit 1; }
[ ! -e "$d" ] || { echo "Use a new OUT directory" >&2; exit 1; }
mkdir -p "$d"/{base,memory,fusion}
cp -Rc build/{pinyin.kbd,Context.mlmodelc} "$d/base/"
for i in contexts.kbl next.kbw links.kbt written.kbt topics.kbs initials.kbr context.kbc neural.kbn fusion.kbf recall.kby domains.kba; do
    cp -c "Data/Language/$i" "$d/base/"
done
"$python" "$t/Memory19/positions.py" "$d/memory"
"$python" "$t/Memory19/train.py" "$d/memory" 11000 320
"$python" "$t/Memory19/reference.py" "$d/memory/memory.kbm" >"$d/reference.tsv"
"$python" "$t/Recall/positions.py" | "$python" "$t/Fusion19/sample.py" >"$d/fusion/positions.tsv"
xcrun swiftc -O -swift-version 6 -parse-as-library -I "$bin" "$bin/KeyboardCore.o" "$bin/KeyboardPinyin.o" \
  "$t/Fusion19/teacher.swift" -o "$d/teacher"
"$d/teacher" "$d/base" <"$d/fusion/positions.tsv" >"$d/fusion/teacher.tsv"
"$q/score" --teacher "$q/model.gguf" <"$d/fusion/teacher.tsv" >"$d/teacher-scores.tsv"
"$python" "$t/LocalQwen/check.py" "$d/fusion/teacher.tsv" "$d/teacher-scores.tsv"
"$python" "$t/Fusion19/tasks.py" "$d/fusion/teacher.tsv" <"$d/fusion/positions.tsv" >"$d/fusion/tasks.tsv"
export COLLECTOR="$d/collect"
xcrun swiftc -swift-version 6 -O -whole-module-optimization -I "$bin" "$bin/KeyboardCore.o" \
  Sources/KeyboardPinyin/*.swift "$t/Fusion19/main.swift" -o "$COLLECTOR"
bash "$t/Fusion19/parallel.sh" "$d/base" Data/Language/expanded.kbx "$d/memory/memory.kbm" train \
  <"$d/fusion/tasks.tsv" >"$d/fusion/features"
"$python" "$t/Fusion19/train.py" "$d/fusion" "$d/teacher-scores.tsv"
shasum -a 256 "$d"/{memory/memory.kbm,fusion/mix.kbj}
