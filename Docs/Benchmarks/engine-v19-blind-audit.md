# v19 静态留出集的二次重叠检查

[预注册](engine-v19-blind-plan.md)按原始训练流和历史评测材料排重。正式回放前又直接检查了这一轮生成的七张训练与开发表。**所有命中均已在原排重结果标记，新增遗漏为零，最终任务指纹保持不变。** [逐文件结果和输入指纹](engine-v19-blind-audit.tsv)只含汇总信息。

将原抽样片段、末词窗口和词长抽取窗口合计 44,913 个探针与实际生成的输入再次逐串比较。探针可相同，不代表最终测试样本数。统计 `hits` 是过滤之前命中的探针数，各表可重叠，不能相加。训练项同时检查四字前文的已见位图。开发项只核查完整窗口是否已标为历史命中，避免把开发材料错误计入训练熟悉度。

- 记忆模型取 4,900,000 行前文加目标，原审计已覆盖全部 3,840 个命中。
- 融合表取前文加实际目标。教师候选表只核对左文，正例已由任务表覆盖。模型生成的干扰候选不作为独立语料句子处理。
- 融合开发表的 29,883 组前文加目标与 v13b 的历史开发表完全相同，对应 v9、v10、v12 静态评测。另核对了简拼专家开发表的 36,192 个目标。两者命中均已被历史排重覆盖。
- 未核实 Qwen 和 MSIME 上游预训练语料、词表上游或其他网页中的相似表达。重叠检查不证明所有外部材料均未包含参考答案。

## 使用本地缓存复核

在项目根目录用 Python 3.13.3 运行以下代码，先完成 [准备步骤](engine-v19-blind-plan.md)，并保留本轮训练和开发中间表。它只用已锁定窗口和语料，不运行输入法引擎。

```python
import json
import sys

sys.path.insert(0, "Tests/Regression")
import v19_holdout as test

test.verify(False)
rows, _ = test.sample()
assert test.data.base.digest(json.dumps(rows, separators=(",", ":")).encode()) == test.ROW_HASH


def read(name, expected):
    path = test.WORK / (name + ".json")
    assert test.data.base.file_digest(path) == expected
    return json.loads(path.read_bytes())


windows = read("windows", test.WINDOW_HASH)
marks = read("audit", test.AUDIT_HASH)
probes = rows + [(src, unit, text[cut-4:]) for (src, unit, text), (cut, _) in zip(rows, windows, strict=True)
                 if cut >= 4]
for (src, unit, text), (_, chosen) in zip(rows, windows, strict=True):
    probes.extend((src, unit, text[a-4:b]) for a, b in chosen)
assert len(marks) == len(probes) == 44913
files = [
    ("v19/memory/pairs.tsv", (0, 1), "train"),
    ("v19/fusion/positions.tsv", (1, 2), "train"),
    ("v19/fusion/tasks.tsv", (1, 2), "train"),
    ("v19/fusion/teacher.tsv", (0,), "train"),
    ("v19/fusion/develop.tsv", (1, 2), "history"),
    ("v13b/dev/data.tsv", (0, 1), "history"),
    ("rank13/tasks.tsv", (2, 1), "history"),
]
print("file", "group", "rows", "hits", "missing", "extra_4gram_probes", "sha256", sep="\t")
for name, columns, group in files:
    path = test.ROOT / "build" / name
    count = 0

    def inputs():
        global count
        with path.open(encoding="utf-8") as f:
            for row in f:
                fields = row.rstrip("\r\n").split("\t")
                count += 1
                yield "".join(fields[i] for i in columns)

    overlap = test.data.scan(probes, inputs())
    position = 0 if group == "history" else 1
    missing = sum(hit and not previous[position] for previous, (hit, _) in zip(marks, overlap, strict=True))
    extra = sum(bool(mask & ~bits) for (_, _, bits), (_, mask) in zip(marks, overlap, strict=True))
    print(name, group, count, sum(hit for hit, _ in overlap), missing, extra if position else "NA",
          test.data.base.file_digest(path), sep="\t", flush=True)
    assert not missing and (position == 0 or not extra)
```
