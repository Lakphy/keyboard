#!/bin/bash
# Build locally or on the macOS runner. Publishing is a separate Linux job.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { printf 'release: %s\n' "$*" >&2; exit 1; }

build=yes
package=no
identity=${KEYBOARD_SIGNING_IDENTITY:-${APPLE_SIGNING_IDENTITY:-}}
profile=${KEYBOARD_NOTARY_PROFILE:-}
for arg in "$@"; do
    case "$arg" in
        --skip-build) build=no ;;
        --package) package=yes ;;
        --adhoc) identity=; profile= ;;
        --skip-notarize) profile= ;;
        --help) echo 'Usage: Scripts/release.sh [--package] [--skip-build] [--adhoc | --skip-notarize]'; exit ;;
        *) fail "Unknown option: $arg" ;;
    esac
done
if [[ $package == yes ]]; then identity=; profile=; fi
[[ -z $profile || -n $identity ]] || fail 'Notarization needs a Developer ID identity'
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || fail 'Requires an Apple Silicon Mac'
version=$(python3 Scripts/version.py)
if [[ $build == yes ]]; then make verify; fi

setup=build/keyboard.app
src="$setup/Contents/Helpers/keyboard.app"
codesign --verify --deep --strict "$setup"
python3 -B Scripts/qwen_bundle.py verify "$src"
for resource in Data/Language/contexts.kbl Data/Language/next.kbw Data/Language/links.kbt Data/Language/written.kbt Data/Language/topics.kbs Data/Language/initials.kbr Data/Language/neural.kbn Data/Language/fusion.kbf Data/Language/recall.kby Data/Language/domains.kba Data/Language/memory.kbm Data/Language/expanded.kbx Data/Language/expert.kbe Data/Language/mix.kbj Data/Language/context.kbc Data/english.txt Data/characters.tsv Data/strokes.tsv build/pinyin.kbd THIRD_PARTY_NOTICES.md; do
    cmp "$resource" "$src/Contents/Resources/${resource##*/}" || fail 'Stale bundle resources'
done

diff -qr build/Context.mlmodelc "$src/Contents/Resources/Context.mlmodelc" || fail 'Stale Core ML model'

mkdir -p dist
work=$(mktemp -d "$PWD/dist/.release.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/keyboard.app"
python3 -B Scripts/setup_info.py "$work/setup.plist"
cmp "$work/setup.plist" "$setup/Contents/Info.plist" || fail 'Stale setup metadata'
ditto --norsrc "$setup" "$app"
method="$app/Contents/Helpers/keyboard.app"
bin="$app/Contents/MacOS/keyboard"
[[ $(lipo -archs "$bin") == arm64 ]] || fail 'Expected arm64 only'
minos=$(xcrun vtool -show-build "$bin" | awk '$1=="minos" { print $2 }')
[[ $minos == 27.0 || $minos == 27.0.0 ]] || fail "Unexpected minimum system: $minos"

# SwiftPM can leave absolute .o paths in the symbol table. Strip the staged
# copy before signing, without touching the app used by make preview or install.
codesign --remove-signature "$app"
codesign --remove-signature "$method"
strip -S "$bin" "$method/Contents/MacOS/keyboard"
if [[ -n ${KEYBOARD_SIGNING_KEYCHAIN:-} ]]; then
    set -- --keychain "$KEYBOARD_SIGNING_KEYCHAIN"
else
    set --
fi

notarize() {
    local submission=$1 target=$2
    shift 2
    xcrun notarytool submit "$submission" --keychain-profile "$profile" "$@" \
        --wait --timeout 20m --output-format json > "$work/notary.json"
    [[ $(plutil -extract status raw -o - "$work/notary.json") == Accepted ]] ||
        fail "Apple did not accept submission $(plutil -extract id raw -o - "$work/notary.json")"
    xcrun stapler staple "$target"
    xcrun stapler validate "$target"
}

if [[ -z $identity ]]; then
    codesign --force --sign - "$method"
    codesign --force --sign - "$app"
    details=$(codesign -dv --verbose=2 "$app" 2>&1)
    grep -qx 'Signature=adhoc' <<<"$details" || fail 'Expected an ad hoc signature'
    status='临时签名，未经 Apple 公证，仅用于测试。macOS 可能阻止运行。'
else
    # Code signatures change the Mach-O bytes. Finalize the innermost code and
    # bind its hashes to the service's Info.plist before signing either app.
    for library in "$method/Contents/Frameworks/"*.dylib; do
        codesign --force --sign "$identity" --timestamp --options runtime "$@" "$library"
    done
    codesign --force --identifier org.lakphy.keyboard.LocalQwen --sign "$identity" \
        --timestamp --options runtime "$@" "$method/Contents/Helpers/score"
    python3 -B Scripts/qwen_bundle.py seal "$method"
    codesign --force --sign "$identity" --timestamp --options runtime "$@" "$method"
    codesign --force --sign "$identity" --timestamp --options runtime "$@" "$app"
    details=$(codesign -dv --verbose=2 "$app" 2>&1)
    grep -q '^Authority=Developer ID Application:' <<<"$details" || fail 'Expected a Developer ID Application certificate'
    grep -Eq '^TeamIdentifier=[A-Z0-9]{10}$' <<<"$details" || fail 'Missing Developer Team ID'
    status='Developer ID 签名，未经 Apple 公证。'
fi
codesign --verify --deep --strict "$app"
python3 -B Scripts/qwen_bundle.py check "$method"

if [[ $package == yes ]]; then
    Scripts/archive.sh zip "$app" "$PWD/dist/keyboard-macos-arm64.zip"
    exit 0
fi

if [[ -n $profile ]]; then
    ditto -c -k --norsrc --keepParent "$app" "$work/submit.zip"
    notarize "$work/submit.zip" "$app" "$@"
fi
stem="keyboard-$version-arm64"
zip="$work/$stem.zip"
dmg="$work/$stem.dmg"
Scripts/archive.sh zip "$app" "$zip"
Scripts/archive.sh dmg "$app" "$dmg"
if [[ -n $identity ]]; then
    codesign --force --sign "$identity" --timestamp "$@" "$dmg"
    if [[ -n $profile ]]; then
        notarize "$dmg" "$dmg" "$@"
        status='Developer ID 签名，应用和磁盘映像均已通过 Apple 公证。'
    fi
    codesign --verify --strict "$dmg"
    Scripts/archive.sh verify-dmg "$app" "$dmg"
fi

notes="keyboard-$version.md"
python3 Scripts/version.py --notes "$work/$notes" >/dev/null
cat >>"$work/$notes" <<EOF

### 下载与安装

- macOS 27 或更新版本，Apple Silicon（arm64）。$status
- 核对同版本的 \`SHA256SUMS.txt\` 后，打开 DMG 或解压 ZIP。把 keyboard 拖到「应用程序」，打开后点「安装并启用」。
- 点「切换到 keyboard」，或从菜单栏输入法菜单选择 keyboard。输入 \`nihao\`，按空格得到「你好」。若列表未刷新，可按助手提示手动添加或注销后重新登录。
EOF
(
    cd "$work"
    shasum -a 256 "$stem.dmg" "$stem.zip" > SHA256SUMS.txt
    shasum -a 256 -c SHA256SUMS.txt
)
mv -f "$dmg" "$zip" "$work/$notes" "$work/SHA256SUMS.txt" dist/
echo "keyboard $version → dist/"
