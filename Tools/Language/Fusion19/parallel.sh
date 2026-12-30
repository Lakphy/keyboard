#!/bin/bash
# Deterministic contiguous shards. Use one private decoder and graph per process.
set -eu
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cat > "$dir/all"
rows=$(wc -l < "$dir/all")
workers=${WORKERS:-4}
split -l "$(((rows + workers - 1) / workers))" "$dir/all" "$dir/shard"
pids=()
for path in "$dir"/shard??; do
    "$COLLECTOR" "$@" < "$path" > "$path.out" &
    pids+=("$!")
done
for p in "${pids[@]}"; do wait "$p"; done
cat "$dir"/shard??.out
