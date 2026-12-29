#!/bin/bash
# Package an already signed input method. Never run, install or re-sign it.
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
[[ -f "$guide" && -s "$guide" && ! -L "$guide" ]] || fail 'Missing Packaging/Install.txt'
grep -Fq '~/Library/Input Methods' "$guide" || fail 'Missing input method installation path'
[[ -d "$2" && ! -L "$2" ]] || fail 'Missing source application'
app=$(cd "$2" && pwd -P)
archive=$3
[[ "$archive" == /* ]] || archive="$PWD/$archive"
[[ ! -L "$archive" && ( ! -e "$archive" || -f "$archive" ) ]] || fail 'Invalid archive path'

verify_app() {
    local bundle=$1
    [[ -d "$bundle" && ! -L "$bundle" ]] || fail 'Missing keyboard.app'
    [[ -z "$(find "$bundle" ! -type d ! -type f -print -quit)" ]] || fail 'Unexpected link or special file'
    [[ -x "$bundle/Contents/MacOS/keyboard" ]] || fail 'Missing keyboard executable'
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$bundle/Contents/Info.plist")" == org.lakphy.inputmethod.keyboard ]] ||
        fail 'Unexpected bundle identifier'
    codesign --verify --deep --strict "$bundle"
}

verify_app "$app"
# Search the raw bytes too. Mach-O debug paths can be invisible to strings.
if grep -aRFq -e '/Users/' -e '/private/var/folders/' -e "$root/" "$app" "$guide"; then
    fail 'Local build path in payload. Strip debug information before signing.'
else
    [[ $? == 1 ]] || fail 'Could not inspect payload'
fi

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
    mkdir "$work/payload"
    ditto --norsrc "$app" "$work/payload/keyboard.app"
    ditto --norsrc "$guide" "$work/payload/Install.txt"
    if [[ $format == zip ]]; then
        ditto -c -k --norsrc "$work/payload" "$file"
    else
        diskutil image create from --format UDZO --volumeName keyboard "$work/payload" "$file" >/dev/null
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
else
    hdiutil verify -quiet "$file"
    diskutil image attach --readOnly --nobrowse --mountPoint "$volume" "$file" </dev/null >/dev/null
    contents=$volume
fi

[[ -z "$(find "$contents" -mindepth 1 -maxdepth 1 ! -name keyboard.app ! -name Install.txt -print -quit)" ]] ||
    fail 'Unexpected item at archive root'
[[ -f "$contents/Install.txt" && ! -L "$contents/Install.txt" ]] || fail 'Missing Install.txt'
cmp -s "$guide" "$contents/Install.txt" || fail 'Installation instructions differ'
verify_app "$contents/keyboard.app"
diff -qr "$app" "$contents/keyboard.app" || fail 'Application contents differ'
eject_volume

# Publish only after the round trip succeeds. Keep any previous archive on error.
if [[ $file != "$archive" ]]; then mv -f "$file" "$archive"; fi
printf 'Verified %s: keyboard.app + Install.txt\n' "$(basename "$archive")"
