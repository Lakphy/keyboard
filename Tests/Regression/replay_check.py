"""Offline causality and session isolation checks for the replay CLI."""
import json
from pathlib import Path
import subprocess
import sys


def main(tool, index, model):
    def query(command, rows):
        request = "".join("\t".join(row) + "\n" for row in rows)
        output = subprocess.run([tool, command, index, model], input=request, encoding="utf-8",
                                check=True, stdout=subprocess.PIPE).stdout
        return [json.loads(line) for line in output.splitlines()]

    # Short contexts require repetition. A recent unopposed four-character
    # history can promote a content word after the very first selection.
    for context, slot in (("周末", 1), ("明天周末", 0)):
        baseline, = query("associate", [(context, "-")])
        first, second = [w for w in ("攀岩", "划船", "骑马", "登高", "野营") if w not in baseline][:2]
        def replay(foil):
            return query("replay-next", [(sid, context, text) for sid, text in
                [("A", first), ("A", first), ("A", foil), ("B", second), ("B", first)]])

        a, b = replay(first), replay(second)
        if a != b or len(a) != 5:
            raise SystemExit("本次提交或上场选择影响了不应改变的预测")
        if a[0] != baseline or a[3] != baseline:
            raise SystemExit("新场次未从空历史开始")
        if a[1][slot] != first or a[2][0] != first or a[4][slot] != second:
            raise SystemExit("历史提交未按顺序学习")
    print("续词回放校验通过，当前答案不影响当前预测，换场无残留")


if __name__ == "__main__":
    main(*(Path(arg) for arg in sys.argv[1:]))
