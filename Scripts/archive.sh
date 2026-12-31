#!/bin/bash
# Package the signed setup app and its embedded input method. Never run or install either.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C

fail() { printf 'archive: %s\n' "$*" >&2; exit 1; }
usage() { fail 'usage: Scripts/archive.sh zip|dmg|verify-zip|verify-dmg APP_PATH ARCHIVE_PATH'; }
[[ $# == 3 ]] || usage
case "$1" in zip|dmg|verify-zip|verify-dmg) ;; *) usage ;; esac
format=${1#verify-}
[[ "$3" == *."$format" ]] || usage

root=$(cd "$(dirname "$0")/.." && pwd -P)
guide="$root/Packaging/Install.txt"
layout="$root/Packaging/DMG/FinderLayout"
background="$root/Packaging/DMG/Background.tiff"
[[ -f "$guide" && -s "$guide" && ! -L "$guide" ]] || fail 'Missing Packaging/Install.txt'
grep -Fq '~/Library/Input Methods' "$guide" || fail 'Missing input method installation path'
if [[ $format == dmg ]]; then
    for asset in "$layout" "$background"; do
        [[ -f "$asset" && -s "$asset" && ! -L "$asset" ]] || fail "Missing $asset"
    done
fi
[[ -d "$2" && ! -L "$2" ]] || fail 'Missing source application'
app=$(cd "$2" && pwd -P)
archive=$3
[[ "$archive" == /* ]] || archive="$PWD/$archive"
[[ ! -L "$archive" && ( ! -e "$archive" || -f "$archive" ) ]] || fail 'Invalid archive path'

verify_app() {
    local bundle=$1 method="$1/Contents/Helpers/keyboard.app"
    [[ -d "$bundle" && ! -L "$bundle" ]] || fail 'Missing keyboard.app'
    [[ -z "$(find "$bundle" ! -type d ! -type f -print -quit)" ]] || fail 'Unexpected link or special file'
    [[ -x "$bundle/Contents/MacOS/keyboard" ]] || fail 'Missing keyboard executable'
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$bundle/Contents/Info.plist")" == org.lakphy.keyboard ]] ||
        fail 'Unexpected setup app identifier'
    [[ -x "$method/Contents/MacOS/keyboard" ]] || fail 'Missing input method executable'
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$method/Contents/Info.plist")" == org.lakphy.inputmethod.keyboard ]] ||
        fail 'Unexpected input method identifier'
    codesign --verify --strict "$method"
    codesign --verify --deep --strict "$bundle"
}

verify_file() {
    [[ -f "$2" && ! -L "$2" ]] && cmp -s "$1" "$2" || fail "Missing or modified $(basename "$2")"
}

verify_app "$app"
python3 -B "$root/Scripts/archive_paths.py" "$app" "$guide"

if [[ $1 == verify-* ]]; then
    [[ -s "$archive" ]] || fail 'Archive not found'
    parent=${TMPDIR:-/tmp}
else
    parent=$(dirname "$archive")
    [[ "$parent/" != "$app/"* ]] || fail 'Archive must be outside the source app'
    mkdir -p "$parent"
    parent=$(cd "$parent" && pwd -P)
    [[ "$parent/" != "$app/"* ]] || fail 'Archive must be outside the source app'
fi

work=$(mktemp -d "$parent/.keyboard-archive.XXXXXXXX")
volume="$work/volume"
eject_volume() {
    # The mount point is created by diskutil. Check its device even if attach
    # was interrupted, and never recursively remove a live mount.
    [[ -d "$volume" ]] || return 0
    local device
    device=$(stat -f %d "$volume") || return 1
    [[ "$device" != "$(stat -f %d "$work")" ]] || return 0
    diskutil eject "$volume" >/dev/null || { sleep 1; diskutil eject "$volume" >/dev/null; }
}
cleanup() {
    local result=$?
    trap - EXIT
    trap '' HUP INT TERM
    eject_volume || fail "Could not eject $volume. Temporary files retained."
    rm -rf "$work"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

file=$archive
if [[ $1 == "$format" ]]; then
    file="$work/keyboard.$format"
    if [[ $format == dmg ]]; then
        # On macOS 27, creating an image directly from a directory omits
        # .DS_Store. Populate a private APFS image before compressing it.
        size=$(du -Ask "$app" | cut -f1)
        diskutil image create blank --format RAW --size "$((size / 1024 + 128))MiB" \
            --volumeName keyboard "$work/stage.raw" >/dev/null
        diskutil image attach --nobrowse --mountPoint "$volume" "$work/stage.raw" </dev/null >/dev/null
        payload=$volume
    else
        payload="$work/payload"
        mkdir "$payload"
    fi
    ditto --norsrc "$app" "$payload/keyboard.app"
    ditto --norsrc "$guide" "$payload/Install.txt"
    if [[ $format == zip ]]; then
        ditto -c -k --norsrc "$payload" "$file"
    else
        ln -s /Applications "$volume/Applications"
        cp "$layout" "$volume/.DS_Store"
        cp "$background" "$volume/.background.tiff"
        chflags hidden "$volume/Install.txt"
        if [[ -d "$volume/.fseventsd" ]]; then mv "$volume/.fseventsd" "$work/events"; fi
        eject_volume
        diskutil image create from --format UDZO "$work/stage.raw" "$file" >/dev/null
    fi
fi

if [[ $format == zip ]]; then
    # Require the exact paths before extraction, including directory entries.
    { printf 'Install.txt\n'; (cd "$app" && find . -print | sed 's|^\.|keyboard.app|'); } | sort > "$work/expected"
    zipinfo -1 "$file" | sed 's|/$||' | sort > "$work/entries"
    cmp -s "$work/expected" "$work/entries" || fail 'Unexpected ZIP entries'
    contents="$work/unpacked"
    mkdir "$contents"
    bsdtar -xf "$file" -C "$contents"
    [[ -z "$(find "$contents" -mindepth 1 -maxdepth 1 ! -name keyboard.app ! -name Install.txt -print -quit)" ]] ||
        fail 'Unexpected item at ZIP root'
else
    hdiutil verify -quiet "$file"
    diskutil image attach --readOnly --nobrowse --mountPoint "$volume" "$file" </dev/null >/dev/null
    contents=$volume
    [[ -z "$(find "$contents" -mindepth 1 -maxdepth 1 ! -name keyboard.app ! -name Install.txt \
        ! -name Applications ! -name .DS_Store ! -name .background.tiff -print -quit)" ]] ||
        fail 'Unexpected item at DMG root'
    [[ -L "$contents/Applications" ]] && readlink -n "$contents/Applications" | cmp -s - <(printf /Applications) ||
        fail 'Invalid Applications shortcut'
    [[ "$(stat -f %Sf "$contents/Install.txt")" == *hidden* ]] || fail 'Expected hidden DMG instructions'
    verify_file "$layout" "$contents/.DS_Store"
    verify_file "$background" "$contents/.background.tiff"
fi

verify_file "$guide" "$contents/Install.txt"
verify_app "$contents/keyboard.app"
diff -qr "$app" "$contents/keyboard.app" || fail 'Application contents differ'
eject_volume

# Publish only after the round trip succeeds. Keep any previous archive on error.
if [[ $file != "$archive" ]]; then mv -f "$file" "$archive"; fi
printf 'Verified %s: keyboard.app + Install.txt\n' "$(basename "$archive")"
