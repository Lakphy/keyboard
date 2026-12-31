#!/bin/bash
# Recreate the original shortlist with the archived Swift sources and v9 resources.
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
files="$root/OfflineData/files/build"
dir="$root/Tools/Language/NeuralRank"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/keyboard-neural.XXXXXXXX")
trap 'rm -r "$tmp"' EXIT
cd "$tmp"
mkdir Data
ln -s "$files/v9/frozen" Data/Language
ln -s "$files/v9/frozen" build
src="$files/neural/snap/Sources/KeyboardPinyin"
swiftc -O -whole-module-optimization \
    "$src"/{Lexicon,ContinuationLexicon,SpellingPrefixes,ContinuationMemory,ContinuationIndex}.swift \
    "$src"/{InitialsRanking,InitialsDomains,InitialsContinuation,TopicIndex,AssociationModel,WordLinkIndex}.swift \
    "$src"/{ContinuationRanking,InitialsIndex,InitialsRanker,NeuralRanker}.swift \
    "$dir/main.swift" -o collect
clang++ -O3 -std=c++17 -ffast-math -Wno-psabi "$dir/train.cpp" -o fit
./collect <"$files/neural/positions-0.tsv" >rows-0.bin &
first=$!
./collect <"$files/neural/positions-1.tsv" >rows-1.bin
wait "$first"
./fit rows-0.bin rows-1.bin neural.kbn
cmp neural.kbn "$root/Data/Language/neural.kbn"
echo "OK neural.kbn"
