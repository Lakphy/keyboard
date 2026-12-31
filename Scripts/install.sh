#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

action=${1:---register}
case "$action" in
    --enable|--register) ;;
    *) echo "用法：Scripts/install.sh [--enable|--register]" >&2; exit 2 ;;
esac

source_app="$PWD/build/keyboard.app/Contents/Helpers/keyboard.app"
directory="$HOME/Library/Input Methods"
destination="$directory/keyboard.app"
bundle_id=org.lakphy.inputmethod.keyboard

is_keyboard_bundle() {
    [ ! -L "$1" ] && [ -d "$1" ] &&
        [ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null)" = "$bundle_id" ]
}

if ! is_keyboard_bundle "$source_app" || [ ! -x "$source_app/Contents/MacOS/keyboard" ]; then
    echo "找不到有效的 build/keyboard.app。请先运行 make app。" >&2
    exit 1
fi
/usr/bin/codesign --verify --strict "$source_app"
mkdir -p "$directory"

# Stage on the destination volume so updating an existing build uses renames.
stage=$(mktemp -d "$directory/.keyboard.XXXXXXXX")
cleanup_install() {
    if [ -d "$stage/previous" ]; then
        if [ -e "$destination" ] || ! mv "$stage/previous" "$destination"; then
            echo "旧版本已保留在 $stage/previous。" >&2
            return
        fi
    fi
    rmdir "$stage" 2>/dev/null || echo "临时安装文件已保留于 $stage" >&2
}
trap cleanup_install EXIT
trap 'exit 1' INT HUP TERM

/usr/bin/ditto "$source_app" "$stage/keyboard.app"
/usr/bin/codesign --verify --strict "$stage/keyboard.app"
if [ -e "$destination" ] || [ -L "$destination" ]; then
    if ! is_keyboard_bundle "$destination"; then
        echo "目标位置已有其他项目或符号链接，已停止安装。$destination" >&2
        exit 1
    fi
    mv "$destination" "$stage/previous"
fi
mv "$stage/keyboard.app" "$destination"
if [ -d "$stage/previous" ]; then
    backup=$(mktemp -d "$PWD/build/backup.XXXXXXXX")
    mv "$stage/previous" "$backup/previous-bundle"
    echo "上一个版本已备份到 $backup/previous-bundle"
fi
echo "已安装到 $destination"
/usr/bin/xcrun swift Tools/Register.swift "$action"
if [ "$action" = --register ]; then
    echo "请在「系统设置 → 键盘 → 文字输入 → 编辑 → ＋ → 简体中文」中添加「keyboard」。"
fi
echo "若旧版本仍在运行或列表未刷新，请注销并重新登录。"
