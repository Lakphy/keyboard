#!/bin/bash
# Simulate a clean install without writing to Applications, the user's
# Library or the system input-source list. Only run on a trusted local build.
set -euo pipefail
[[ ( $# == 1 || ( $# == 2 && $2 == --typing ) ) && -f $1 ]] || {
    echo "Usage: Scripts/test-fresh-install.sh FILE.dmg|FILE.zip [--typing]" >&2
    exit 2
}
typing=${2:-}
image=$1
[[ $image == /* ]] || image="$PWD/$image"
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/keyboard-new.XXXXXXXX")
volume="$work/volume"
cleanup() {
    if [[ -d $volume && $(stat -f %d "$volume") != $(stat -f %d "$work") ]]; then
        diskutil eject "$volume" >/dev/null || { echo "Eject failed. Kept $work" >&2; return 1; }
    fi
    rm -rf "$work"
}
trap cleanup EXIT
mkdir "$work/Applications" "$work/Home" "$work/Temp"
xcrun swiftc -swift-version 6 -parse-as-library Sources/keyboard/{InputMethodFiles,InputSourceSetup,LocalQwen,LocalQwenProcess}.swift \
    Tools/Language/LocalQwen/clean-install.swift -o "$work/install"
if [[ -n $typing ]]; then
    b=.build/release
    cp Sources/KeyboardPinyin/Resources/emoji.kbi "$work/"
    xcrun swiftc -swift-version 6 -O -parse-as-library -I "$b" "$b"/Keyboard*.o \
        Sources/keyboard/{Candidate*,GridMotion,InputSession,InputScenario,LocalQwen*,Runtime,SessionDiagnostics,SpellingRanker,StripMotion,Preview}.swift \
        Tools/Language/LocalQwen/typing.swift -o "$work/typing"
fi
app="$work/Applications/keyboard.app"
case "$image" in
    *.dmg)
        diskutil image attach --readOnly --nobrowse --mountPoint "$volume" "$image" </dev/null >/dev/null
        [[ $(readlink "$volume/Applications") == /Applications ]]
        ditto "$volume/keyboard.app" "$app"
        diskutil eject "$volume" >/dev/null
        ;;
    *.zip)
        mkdir "$work/unpacked"
        bsdtar -xf "$image" -C "$work/unpacked"
        mv "$work/unpacked/keyboard.app" "$app"
        ;;
    *) exit 2 ;;
esac
codesign --verify --deep --strict "$app"
offline() {
    env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$work/Home" CFFIXED_USER_HOME="$work/Home" \
        TMPDIR="$work/Temp/" Tools/Offline/run.sh "$@"
}
offline "$app/Contents/MacOS/keyboard" --check
offline "$work/install" "$work"
installed="$work/Home/Library/Input Methods/keyboard.app"
codesign --verify --deep --strict "$installed"
# Corrupt only the disposable assistant copy, preserving file sizes.
resources="$app/Contents/Helpers/keyboard.app/Contents/Resources/LocalQwen"
for item in model.gguf manifest.json; do
    printf X | dd of="$resources/$item" bs=1 count=1 conv=notrunc 2>/dev/null
    offline "$work/install" "$work" --damaged
    ditto "$installed/Contents/Resources/LocalQwen/$item" "$resources/$item"
done
# Remove the simulated Applications copy to rule out any dependency on it.
rm -rf "$app"
if [[ -n $typing ]]; then
    # Start with a new path and no per-app Metal warmup. Each invocation
    # runs in a new process with disposable profiles.
    probe() { offline "$work/typing" "$installed" --bundled "$@"; }
    probe --cold-off
    probe --cold-on
    probe --example
    probe
    probe --burst
fi
offline "$installed/Contents/MacOS/keyboard" --check-qwen | tee "$work/check.log"
grep -q '关闭千问后已停止增强' "$work/check.log"
[[ ! -e "$work/Home/Library/Application Support/keyboard/LocalQwen" ]]
echo '离线新装自检通过，未写入系统输入源'
