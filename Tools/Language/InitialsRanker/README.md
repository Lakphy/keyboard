# 上下文简拼排序器

在仓库根目录运行 `python3 -B Tools/Language/InitialsRanker/train.py`，核对输出的四个系数和 [InitialsRanker.swift](../../../Sources/KeyboardPinyin/InitialsRanker.swift) 中的权重。脚本需要 Swift 编译器和 Python 3，使用临时文件，仅读取本地资源，不会改写应用、词库或源码。

需先准备词典索引 `build/pinyin.kbd`、仓库中配套的 `Data/Language` 文件，以及 `build/association/source` 中经 [corpus.py](../corpus.py) 校验的四份训练输入。来源和许可见[数据说明](../../../THIRD_PARTY_NOTICES.md)。

- Common Voice 的 `cn.txt`、`sentence-collector.txt`、`wiki.zh-cn.txt` 以词典代价切分。LCCC 的 `lccc_base_train.jsonl.gz` 取前 26,000 条对话，沿用原始空格分词。
- 每个汉字片段最多保留目标词之前的 12 个连续汉字。按前文、首字母和目标词去重。每种来源取前 120,000 条真实候选列表中存在目标词和同码竞争者的样本，按原始行的 SHA-256 确定约 10% 的内部验证样本。
- 对生产解码器选出的前九名计算列表交叉熵，原分数作为固定偏置，以六步牛顿法优化带 L2 正则的四个系数。特征依次为语料词先验、上下文向量的提升量、语义关联和词典或直接搭配证据。
- 实际推理仅在首选和次选分差不超过 2、没有强搭配保护的普通简拼中执行。原始分数加入 60% 的模型修正，挑战者至少要多 0.2 分才能替换首选。仅前五可参与，原前五和前九的集合不变。

本版训练 215,955 条，内部验证 24,045 条，验证首选命中从 17,345 增至 17,402。基础统计模型已接触过这些训练流，且此处预先排除了前九未命中的样本。该数字只用来复核训练，产品准确率要在独立语料上统计。
