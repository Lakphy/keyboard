#!/bin/bash
# Only --fetch may download. A normal app build consumes a verified local cache.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../../.."
cache="$PWD/build/v19/qwen"
out="$cache/runtime"
fetch=false
assets=false
bundle=
while (( $# )); do
    case "$1" in
        --install) out="$HOME/Library/Application Support/keyboard/LocalQwen" ;;
        --fetch) fetch=true ;;
        --assets-only) assets=true ;;
        --bundle) shift; bundle="${1:?Expected input method app path}" ;;
        *) echo "usage: $0 [--fetch] [--install | --assets-only] | --bundle APP" >&2; exit 2 ;;
    esac
    shift
done
[[ $(uname -m) == arm64 && $(uname -s) == Darwin ]] || { echo 'Requires Apple Silicon macOS' >&2; exit 1; }
mkdir -p "$cache/include"
if [[ -n $bundle ]]; then
    [[ $assets == false && $fetch == false && $out == "$cache/runtime" ]] || exit 2
    [[ -f "$bundle/Contents/Info.plist" && -d "$bundle/Contents/Resources" ]] || exit 2
    out="$bundle/Contents/Resources/LocalQwen"
elif [[ $assets == true && $out != "$cache/runtime" ]]; then
    exit 2
fi
if [[ $assets == false && ( -e "$out" || -L "$out" ) ]]; then
    echo "Move the previous directory aside before preparing a new runtime at $out" >&2
    exit 1
fi
stage=$(mktemp -d "$cache/.prepare-qwen.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
verify() { [[ -f "$1" && ! -L "$1" && $(shasum -a 256 "$1" | cut -d" " -f1) == "$2" ]]; }
obtain() {
    local name="$1" digest="$2" url="$3"
    if verify "$cache/$name" "$digest"; then return; fi
    if [[ $fetch != true || ${KEYBOARD_OFFLINE:-0} == 1 ]]; then
        echo "Missing or incorrect $name. Restore the offline assets or run make qwen-assets." >&2
        exit 1
    fi
    curl --proto '=https' --proto-redir '=https' -fL --retry 3 "$url" -o "$stage/download"
    verify "$stage/download" "$digest" || { echo "Integrity check failed for $name" >&2; exit 1; }
    mv "$stage/download" "$cache/$name"
}
obtain model.gguf 1c728e4fe4abb28cde33b59cd66396e62b2ef755f53db44cdb54e9655b863782 \
    'https://huggingface.co/mradermacher/Qwen3-0.6B-Base-GGUF/resolve/b8b11a6dbbb14c739e25018f3f77abac860c28f4/Qwen3-0.6B-Base.Q4_K_M.gguf'
obtain library.tar.gz 4b344f7970564818e2e47d80a0565a90bd417cfea7d06bf11ae8fd4199b22823 \
    'https://github.com/ggml-org/llama.cpp/releases/download/b7928/llama-b7928-bin-macos-arm64.tar.gz'
src='https://raw.githubusercontent.com/ggml-org/llama.cpp/b7928'
mkdir "$stage/include"
obtain include/llama.h e493c700ee7e53155e5b36e9b3a358e45114cf554c17685389c18cc0a4cca90f "$src/include/llama.h"
cp "$cache/include/llama.h" "$stage/include/"
while read -r digest header; do
    obtain "include/$header" "$digest" "$src/ggml/include/$header"
    cp "$cache/include/$header" "$stage/include/"
done <<'LIST'
3793a2175be355619cc426982706b7fa94ad801b66d2aeef4b95e68c434ba0ef ggml-alloc.h
3774c77515070f40f7dfb0aefdcb36f940537730e5891431dfeea338723923d5 ggml-backend.h
1aafe97e576ea38c0da57517fb2492955d0b69c1a799842481fc069d6d9d28ef ggml-cpu.h
2919321813be96e0f5d6ba36e7ed634a518de0fbe834902ad8f5a402f906e302 ggml-opt.h
a141f58665b2e112430ec078df96b95cc138e3fd30fccc8858b5e7effbf66c81 ggml.h
d2eec8b938aa04ccec9bc4ce8a6a6dcf70d942c37d2bb3113e426d9307d51385 gguf.h
LIST
if [[ $assets == true ]]; then
    echo "Verified LocalQwen build assets in $cache"
    exit 0
fi
tar -xzf "$cache/library.tar.gz" -C "$stage"
lib="$stage/llama-b7928"
run="$stage/runtime"
mkdir "$run"
rpath=@loader_path
if [[ -n $bundle ]]; then rpath=@loader_path/../Frameworks; fi
for f in "$lib"/lib{llama,ggml,ggml-{base,cpu,metal,blas,rpc}}.0.dylib; do
    cp -L "$f" "$run/"
    codesign --verify --strict "$run/${f##*/}"
done
cp "$lib/LICENSE" "$run/llama-LICENSE"
cp -c "$cache/model.gguf" "$run/model.gguf" || cp -X "$cache/model.gguf" "$run/model.gguf"
xattr -c "$run/model.gguf"
xcrun clang++ -std=c++17 -O3 -I"$stage/include" Tools/Language/LocalQwen/score.cpp \
    -framework Accelerate -L"$lib" -lllama -lggml -lggml-base -Wl,-rpath,"$rpath" -o "$run/score"
codesign --force --identifier org.lakphy.keyboard.LocalQwen --sign - "$run/score"
codesign --verify --strict -R='identifier "org.lakphy.keyboard.LocalQwen"' "$run/score"
if [[ -n $bundle ]]; then
    # macOS signs executable code in Helpers and Frameworks separately from data.
    umask 022
    mkdir "$out" "$bundle/Contents/Helpers" "$bundle/Contents/Frameworks"
    chmod 755 "$run/score" "$run/"*.dylib
    chmod 644 "$run/model.gguf" "$run/llama-LICENSE"
    mv "$run/score" "$bundle/Contents/Helpers/"
    mv "$run/"*.dylib "$bundle/Contents/Frameworks/"
    mv "$run/model.gguf" "$run/llama-LICENSE" "$out/"
    python3 -B Scripts/qwen_bundle.py seal "$bundle"
    exit 0
fi
shasum -a 256 "$run/score" | cut -d" " -f1 >"$run/score.sha256"
printf '明天我想去\t北京\t编辑\t背景\n' | "$run/score" --teacher "$run/model.gguf" | \
    awk -F '\t' 'NF==4 && $2>$3 && $2>$4 {ok=1} END{exit !ok}'
mkdir -p "$(dirname "$out")"
mv "$run" "$out"
echo "LocalQwen prepared in $out"
