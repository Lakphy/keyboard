#!/usr/bin/env python3
"""核对 keyboard 的发布版本、标签和更新日志，成功时只打印版本号。"""

import argparse
from datetime import date
from pathlib import Path
import plistlib
import re
from xml.parsers.expat import ExpatError


ROOT = Path(__file__).resolve().parents[1]
INFO = ROOT / "Packaging" / "Info.plist"
CHANGELOG = ROOT / "CHANGELOG.md"
NUMBER = r"(?:0|[1-9][0-9]*)"


def read_version(path: Path) -> str:
    try:
        info = plistlib.loads(path.read_bytes())
    except (plistlib.InvalidFileException, ExpatError, ValueError) as error:
        raise ValueError(f"无法解析 {path.name}") from error
    if not isinstance(info, dict):
        raise ValueError("Info.plist 顶层必须是字典")
    version = info.get("CFBundleShortVersionString")
    if not isinstance(version, str) or not re.fullmatch(rf"{NUMBER}\.{NUMBER}\.{NUMBER}", version):
        raise ValueError("CFBundleShortVersionString 必须是三段版本号，如 1.2.3")
    build = info.get("CFBundleVersion")
    if not isinstance(build, str) or not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("CFBundleVersion 必须是正整数字符串")
    for key, expected in (("CFBundleIdentifier", "org.lakphy.inputmethod.keyboard"),
                          ("LSMinimumSystemVersion", "27.0")):
        if info.get(key) != expected:
            raise ValueError(f"{key} 应为 {expected}")
    return version


def release_notes(markdown: str, version: str) -> str:
    """Keep nested Markdown and stop at the next level-one or level-two heading."""
    heading = re.compile(r"^ {0,3}##[ \t]+\[" + re.escape(version) + r"\](.*)$")
    found = collecting = False
    body = []
    fence = ""
    for line in markdown.splitlines():
        # Examples inside fenced code blocks can resemble release headings.
        if fence:
            marker = line.strip()
            if marker.startswith(fence) and not marker.strip(fence[0]):
                fence = ""
        elif opening := re.match(r"^ {0,3}(`{3,}|~{3,})", line):
            fence = opening[1]
        elif re.match(r"^ {0,3}#{1,2}(?:[ \t]|$)", line):
            collecting = False
            match = heading.fullmatch(line)
            if not match:
                continue
            if found:
                raise ValueError(f"CHANGELOG.md 重复记录了 {version}")
            suffix = re.fullmatch(r"[ \t]+-[ \t]+([0-9]{4}-[0-9]{2}-[0-9]{2})[ \t]*", match[1])
            if not suffix:
                raise ValueError(f"更新日志标题应为 ## [{version}] - YYYY-MM-DD")
            try:
                date.fromisoformat(suffix[1])
            except ValueError as error:
                raise ValueError(f"更新日志中的日期无效 {suffix[1]}") from error
            found = collecting = True
            continue
        if collecting and (body or line.strip()):
            body.append(line)
    if not found:
        raise ValueError(f"CHANGELOG.md 缺少 {version} 的更新记录")
    if not body:
        raise ValueError(f"CHANGELOG.md 中 {version} 的正文为空")
    while not body[-1].strip():
        body.pop()
    return "\n".join(body) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--tag", metavar="vX.Y.Z", help="核对 Git 标签与应用版本")
    parser.add_argument("--github-output", metavar="PATH", type=Path, help="追加 version 和 tag 两项输出")
    parser.add_argument("--notes", metavar="PATH", type=Path, help="将当前版本的更新正文写入文件")
    args = parser.parse_args()
    try:
        version = read_version(INFO)
        tag = f"v{version}"
        if args.tag is not None and args.tag != tag:
            raise ValueError(f"标签应为 {tag}，收到 {args.tag!r}")
        notes = release_notes(CHANGELOG.read_text(encoding="utf-8-sig"), version)
        paths = [path.resolve() for path in (args.github_output, args.notes) if path is not None]
        if len(set(paths)) != len(paths) or any(path in (INFO, CHANGELOG) for path in paths):
            raise ValueError("发布输出不能覆盖输入或共用同一文件")
        if args.notes:
            args.notes.write_text(notes, encoding="utf-8")
        if args.github_output:
            with args.github_output.open("a+b") as output:
                if output.tell():
                    output.seek(-1, 2)
                    if output.read(1) != b"\n":
                        output.write(b"\n")
                output.write(f"version={version}\ntag={tag}\n".encode("ascii"))
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print(version)


if __name__ == "__main__":
    main()
