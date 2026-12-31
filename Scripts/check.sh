#!/bin/sh
# IMK also reads the connection name from the signed main bundle. Isolate the
# test copy so the installed input method can keep serving the user's apps.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "$PWD/build/check.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/keyboard.app"
setup=build/keyboard.app
codesign --verify --deep --strict "$setup"
python3 -B Scripts/setup_info.py "$work/setup.plist"
cmp "$work/setup.plist" "$setup/Contents/Info.plist"
"$setup/Contents/MacOS/keyboard" --check
/usr/bin/ditto "$setup/Contents/Helpers/keyboard.app" "$app"
python3 -B Scripts/qwen_bundle.py check "$app"
info="$app/Contents/Info.plist"
res="$app/Contents/Resources"
for key in CFBundleIconFile CFBundleIconName; do
    test "$(plutil -extract "$key" raw -o - "$info")" = "$(plutil -extract "$key" raw -o - build/icons.plist)"
done
test -s "$res/Assets.car"
cmp Sources/KeyboardPinyin/Resources/emoji.kbi "$res/emoji.kbi"
cmp Data/Language/contexts.kbl "$res/contexts.kbl"
cmp Data/Language/next.kbw "$res/next.kbw"
cmp Data/Language/links.kbt "$res/links.kbt"
cmp Data/Language/written.kbt "$res/written.kbt"
cmp Data/Language/topics.kbs "$res/topics.kbs"
cmp Data/Language/initials.kbr "$res/initials.kbr"
cmp Data/Language/neural.kbn "$res/neural.kbn"
cmp Data/Language/domains.kba "$res/domains.kba"
cmp Data/Language/recall.kby "$res/recall.kby"
cmp Data/Language/memory.kbm "$res/memory.kbm"
cmp Data/Language/expanded.kbx "$res/expanded.kbx"
cmp Data/Language/expert.kbe "$res/expert.kbe"
cmp Data/Language/mix.kbj "$res/mix.kbj"
cmp Data/Language/fusion.kbf "$res/fusion.kbf"
cmp Data/Language/context.kbc "$res/context.kbc"
diff -qr build/Context.mlmodelc "$res/Context.mlmodelc"
test -s "$res/$(plutil -extract CFBundleIconFile raw -o - "$info").icns"
menu="$(plutil -extract tsInputMethodIconFileKey raw -o - "$info")"
test -s "$res/$menu"
test "$(plutil -extract TISIconIsTemplate raw -o - "$info")" = true
mode=":ComponentInputModeDict:tsInputModeListKey:org.lakphy.inputmethod.keyboard.Pinyin"
for key in tsInputModeMenuIconFileKey tsInputModePaletteIconFileKey; do
    test "$(/usr/libexec/PlistBuddy -c "Print $mode:$key" "$info")" = "$menu"
done
echo "应用图标、输入源菜单和选取面板图标资源通过"
id="org.lakphy.inputmethod.keyboard.check$$"
sed -i '' "s/org\.lakphy\.inputmethod\.keyboard/$id/g" "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
if ! "$app/Contents/MacOS/keyboard" --check >"$work/output.log" 2>&1; then
    cat "$work/output.log"
    exit 1
fi
cat "$work/output.log"
if grep -Eiq 'could not register|Failed.*register NSConnection' "$work/output.log"; then
    exit 1
fi
grep -q '48 轮跨帧测试通过' "$work/output.log"
