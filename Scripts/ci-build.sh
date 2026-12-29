#!/bin/bash
# Shared by both workflows. Keep the Xcode selection local to this job.
set -euo pipefail
cd "$(dirname "$0")/.."

for xcode in /Applications/Xcode_27.3.app /Applications/Xcode_27.2.app /Applications/Xcode.app; do
    if [[ -d "$xcode/Contents/Developer" ]]; then
        export DEVELOPER_DIR="$xcode/Contents/Developer"
        break
    fi
done
sw_vers
xcodebuild -version
swift --version
[[ $(uname -m) == arm64 && $(sw_vers -productVersion) == 27.* ]] || {
    echo 'Expected a macOS 27 arm64 runner' >&2; exit 1;
}
[[ $(xcrun --sdk macosx --show-sdk-version) == 27.* ]] || {
    echo 'Expected the macOS 27 SDK' >&2; exit 1;
}
if [[ -n ${GITHUB_ENV:-} ]]; then printf 'DEVELOPER_DIR=%s\n' "$DEVELOPER_DIR" >> "$GITHUB_ENV"; fi
make verify
