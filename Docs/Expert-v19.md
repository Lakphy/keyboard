# v19 简拼上下文重排

逐键路径由 Swift 在本机读表。离线教师是 [MSIME 按键重排模型 25M](https://huggingface.co/msime/pinyin-ime-keystroke-reranker-25M/tree/9ce963999bd40ebede9f73f7e39a200e8d50f25e)，8 层、8 头、448 维、12,288 个词元。应用无需 Python 或 ONNX Runtime，不向外发送前文。

## 在线做了什么

- 只处理 2～4 位纯简拼。前文至少 4 个连续汉字、至少两个候选可打分、首项可以打分且没有强搭配证据时才启用。单音节竞争、整句解码、学习词优先和无模型路径沿用原有逻辑。
- 先看候选前两个字。各自计算有上文与仅有词内前缀时的对数概率差，抵消高频词本身的优势。教师的隐状态、归一化常数和输出投影已预先写入表中，查找按 3、2、1 字回退。
- 再看最多 16 字的句内前文。最近 14 个位置各查一次最长可用后缀，最近位置减半避免重复，前一位置单独计分，更早的 12 个位置取平均。秩 64 的蒸馏投影预测候选首字受到的额外影响，同池减均值后叠加。遇到非汉字重置，不跨标点。
- 每个候选的增量限于 ±2。现有语法排序的首项竞争乘 0.20，余位乘 0.14。首项只在原前五中竞争，最多从 16 项选出 9 项。无候选生成能力，已有候选池的召回构成上限。
- `expert.kbe` 采用 KBE2 格式。每行有独立浮点缩放系数和有符号 8 位向量，主表另存归一化常数。Swift 尝试映射文件，散列桶有 32 项硬上限。文件缺失、头部或长度异常时保留原排序。模型加载不遍历整个文件，分发完整性应另查发布哈希。

## 构建与来源

在仓库根目录运行，工作目录应位于被忽略的 `build/` 下。实测使用 Python 3.13.3、NumPy 2.2.5、ONNX Runtime CPU 1.21.1。只有显式的 `--fetch` 会请求缺少的教师文件和训练语料，读取前检查固定 SHA-256。模型仓库里原文件名是 `lm_step.ort`，工作区改名为 `teacher.ort`。

```sh
python3 -m pip install numpy==2.2.5 onnxruntime==1.21.1
d=build/v19/expert
python3 -B Tools/Language/Expert/project.py "$d" --fetch
python3 -B Tools/Language/Expert/distill.py "$d"
python3 -B Tools/Language/Expert/factor.py "$d"
python3 -B Tools/Language/Expert/pack.py "$d" "$d/expert.kbe"
shasum -a 256 "$d/expert.kbe"
```

1. `project.py` 用 LCCC-base 训练分片前 12 万段对话和 `Data/pinyin.tsv` 的词频选上下文。保留句首、9,908 个汉字、58,000 个双字和 22,000 个三字后缀。通过官方 ORT 图取得隐状态与归一化项，以单位基向量读取其输出投影。
2. `distill.py` 从同一训练分片第 120,001～180,000 段对话以及 Common Voice 的 `cn.txt` 选取 12,060 个 8～24 字连续片段，获得 101,261 个位置的完整前缀隐状态。不同片段的注意力掩码相互隔离。训练源修订与散列见 [corpus.py](../Tools/Language/corpus.py)。
3. `factor.py` 用岭回归预测完整前缀与短后缀的隐状态差，保留预测协方差最高的 64 个方向。把投影折入各上下文行和读出行，运行时无需矩阵分解。
4. `pack.py` 量化后写出紧凑表，内嵌原始 `model.json` 和 `attribution`。检查后部署到 `Data/Language/expert.kbe`。不同 BLAS、线程或浮点运算顺序可影响分解及量化字节。

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| 教师 lm_step.ort | 30,834,960 | `827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f` |
| 本次 expert.kbe | 65,476,838 | `99b00affc778e5f222e65a70a0060d7eb53a95ebddd2c3b0e395ca0808436dce` |

查表以空间换时间，文件体积大于原始教师。MSIME 权重按 [Apache 2.0](../Tools/Language/Expert/LICENSE) 分发，保留上游 [NOTICE](../Tools/Language/Expert/NOTICE) 和 [模型说明与语料署名](../Tools/Language/Expert/model.json)。本项目新增投影、蒸馏、量化及 Swift 实现。再分发应随附这些文件和仓库的第三方声明。

## 在同一输入集重放

四列 TSV 依次是来源、目标词、左侧上下文、首字母，无表头。使用公开开发样例，避免输入个人记录。基线目录需包含 `pinyin.kbd` 和 `contexts.kbl` 及相邻依赖，比较原排序时移除该目录中的 `expert.kbe`。可用 `--tool` 指定构建出的 keyboard-tool。

```sh
swift build -c release --product keyboard-tool
python3 -B Tools/Language/Expert/compare.py build/v19/expert --fetch \
  --baseline-dir build/v13b/frozen --tasks build/rank13/tasks.tsv --limit 2000
swift test --filter ExpertRankerTests
```

`compare.py` 按上下文和简拼的 SHA-256 取子集，省略 `--limit` 时跑全量。完整教师以最多 64 字前文和前九项中同长度的候选建前缀树，一次推理共用父节点。无足够候选的例子仍计入总分，沿用原首选。只打印汇总值。Python 计时包括构造前缀树和 CPU 模型调用，排除基线候选生成及首次加载。

### 开发对照

固定 v13b 的词典和其他模型，当前 Swift 引擎仅切换 KBE2。统计完全消费简拼且候选文本等于目标词的样例数。

| 历史开发样例 | Top 1 | Top 5 | Top 9 |
| --- | ---: | ---: | ---: |
| 全部 36,192 条，原排序 | 18,279 | 25,937 | 27,859 |
| 全部 36,192 条，KBE2 | 18,366 | 25,964 | 27,877 |
| 其中对话 7,750 条，原排序 | 4,280 | 5,910 | 6,279 |
| 其中对话 7,750 条，KBE2 | 4,289 | 5,911 | 6,286 |

同一历史集取 2,000 条，首选命中数分别为原排序 1,033，KBE2 1,046，原前九项交给完整教师 1,035，完整教师分数减去 0.2 倍原零基排名 1,073。完整教师有 1,947 条满足打分条件，单线程调用中位耗时约 19 毫秒。KBE2 以 16 项候选热缓存重复打分的独立 Swift 微测平均约 6.5 微秒。两者计时范围不同，均不代表从按键到渲染的耗时。

这些题用于开发比较和融合选择。未用答案拟合教师投影或岭回归。上游权重的全部预训练文本无法排重，历史结果也不能替代独立盲测。轻量路径仍有近似误差，短于 4 字的前文沿用原排序。
