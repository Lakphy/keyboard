#!/bin/bash
# Download verified official release files only with an explicit --fetch.
# Expand the package as data. Do not run its installer or launch the app.
set -euo pipefail
case "${1:-}" in
  --fetch|"") ;;
  *) echo "usage: $0 [--fetch]" >&2; exit 2 ;;
esac
source_dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$source_dir/../.." && pwd)
mkdir -p "$root/build/v10/eval/rime"
cd "$root/build/v10/eval/rime"
fetch=${1:-}
check_release() {
    local path=$1 url=$2 sha=$3
    if [[ ! -e $path && $fetch == --fetch ]]; then
        curl --http1.1 -fLsS --retry 2 --max-time 180 -o "$path.tmp" "$url"
        mv "$path.tmp" "$path"
    fi
    printf '%s  %s\n' "$sha" "$path" | shasum -a 256 -c -
}
check_release librime.tar.bz2 \
    https://github.com/rime/librime/releases/download/1.19.0/rime-1.19.0-macOS-universal.tar.bz2 \
    cf6ab85ebf5b4ac63db1ca227520e4d7c3a149601691f42d8cfa2872da956154
check_release deps.tar.bz2 \
    https://github.com/rime/librime/releases/download/1.19.0/rime-deps-1.19.0-macOS-universal.tar.bz2 \
    27545ddd36d036b8ca67b2f58f9db09d7e0aba0911c0ac24f7d5b5381d432fd6
check_release Squirrel.pkg \
    https://github.com/rime/squirrel/releases/download/1.1.2/Squirrel-1.1.2.pkg \
    614746013212937623d5bbab9901e9c43d1ec937aa32307d6b6092a05e308287
if [[ ! -d dist ]]; then tar xjf librime.tar.bz2; fi
if [[ ! -d expanded ]]; then pkgutil --expand-full Squirrel.pkg expanded; fi
# Use the OpenCC data bundled with the engine. Keep Squirrel's schemas,
# dictionaries and essay frequencies intact.
tar xjf deps.tar.bz2 share/opencc
find expanded/Payload/Squirrel.app/Contents/SharedSupport -maxdepth 1 -type f -exec cp {} share/ \;
clang++ -std=c++17 -O2 -Wall -Wextra -I dist/include -L dist/lib -lrime \
    -Wl,-rpath,@executable_path/dist/lib "$source_dir/v10_rime.cc" -o probe
