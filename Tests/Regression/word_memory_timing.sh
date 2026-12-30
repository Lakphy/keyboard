#!/bin/bash
set -eu
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
{
    echo 'import KeyboardPinyin'
    sed '/if projected == nil { prepare() }/d' Sources/KeyboardPinyin/WordMemory.swift
} > "$temp/WordMemory.swift"
xcrun swiftc -parse-as-library -swift-version 6 -whole-module-optimization -O -I .build/release \
    .build/release/KeyboardCore.o .build/release/KeyboardPinyin.o \
    "$temp/WordMemory.swift" Tests/Regression/word_memory_timing.swift -o "$temp/time"
"$temp/time" Data/Language/memory.kbm
