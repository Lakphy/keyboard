#!/bin/sh
# Create an isolated, offline virtual environment from a restored archive.
set -eu
tools=$(CDPATH='' cd "$(dirname "$0")" && pwd -P)
root=$(CDPATH='' cd "$tools/../.." && pwd -P)
case "${1:-}" in
    train|expert) profile=$1 ;;
    *) echo "Usage: $0 {train|expert} [new-venv-directory]" >&2; exit 2 ;;
esac
[ "$#" -le 2 ] || exit 2
python=${PYTHON:-python3.13}
target=${2:-"$root/build/offline-env/$profile"}
inputs=${KEYBOARD_ENVIRONMENT:-"$root/OfflineData/files/environment"}
requirements="$tools/environment.$profile.txt"
[ -d "$inputs/wheels" ] && [ -s "$requirements" ] || {
    echo "Restore the offline wheel archive first: $inputs/wheels" >&2
    exit 1
}

"$python" -I -c '
import platform, sys, sysconfig
if (sys.platform != "darwin" or platform.machine() != "arm64"
        or sys.implementation.name != "cpython" or sys.version_info[:2] != (3, 13)
        or sysconfig.get_config_var("Py_GIL_DISABLED")):
    sys.exit("Use standard CPython 3.13 running natively on Apple Silicon.")
'
# venv reuses an existing directory by default. Never mix the two NumPy versions.
mkdir -p "$(dirname "$target")"
mkdir "$target" || { echo "Choose a new directory: $target" >&2; exit 1; }
export PIP_CONFIG_FILE=/dev/null
"$python" -I -m venv "$target"
"$target/bin/python" -I -m pip --isolated --disable-pip-version-check --no-cache-dir install \
    --no-index --find-links "$inputs/wheels" --only-binary=:all: --require-hashes -r "$requirements"
"$target/bin/python" -I -m pip --isolated --disable-pip-version-check check
if [ "$profile" = train ]; then
    "$target/bin/python" -I -c 'import numpy, torch, coremltools, pyarrow.parquet, pypinyin, PIL.Image'
else
    "$target/bin/python" -I -c 'import numpy, onnxruntime'
fi
echo "Ready: $target/bin/python"
