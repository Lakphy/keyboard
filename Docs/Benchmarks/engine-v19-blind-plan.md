# v19 静态盲测预注册

本轮提前固定四组新测试输入、词界、任务和三个主指标。沿用 [v13b 的配对方法](engine-v13b-blind-plan.md)，基线采用 v13b，等 v19 的程序和模型冻结后一次回放。只在本机做非商业评测。样本不用于调参、训练或制词，也不发布原文、逐项预测或个人输入。

## 来源与抽样

| 来源 | 选取规则与重抽样单位 | 不重复片段 | 抽取 |
|---|---|---:|---:|
| [DuRecDial 2.0](https://github.com/liuzeming01/DuRecDial/tree/1309cc072afd0b832e899e49c62906e700ff6acf) | 中文测试集只读 conversation，移除分词空格，按对话聚类 | 20,307 | 5,000 |
| [Vue 中文文档](https://github.com/vuejs-translations/docs-zh-cn/tree/8913dbccca4c5004f51d2f54c5e1c42e284b7cd9/src) | guide、api、tutorial 的 Markdown，去除代码块、行内代码、标签、注释和脚本，按文件聚类 | 6,656 | 2,000 |
| [电商评价](https://github.com/SophonPlus/ChineseNlpCorpus/tree/a0b781d72158bde242c0626c9e354d2b328865ff/datasets/online_shopping_10_cats) | 只读 review，剔除酒店类别，按原始评论聚类 | 162,100 | 3,000 |
| [CLUENER2020](https://github.com/CLUEbenchmark/CLUENER2020) | test 和 dev 中的新闻语句，按完整语句聚类 | 5,636 | 2,000 |

对话是刘泽明等人收集的双人推荐任务，数据条款为 CC BY-NC-SA 4.0。本文用它测模拟口语，话题受推荐场景和角色限制。Vue 文字由 Evan You 与 Vue 文档贡献者依 CC BY 4.0 提供，不使用图片。电商评价及新闻原文的权利仍归各自权利人，公开存取不代表可再分发。电商评价和此前外卖评价由同一仓库收录，CLUENER 与此前部分任务同属 CLUE，均使用不同数据集。未声称来源网站或作者完全互斥。

按表中顺序取 6 至 64 字连续汉字段，全局完全相同只保留首次出现。分组按 v19 固定散列排序抽取，过滤后不补抽。依次扫描历史评测输入、可核验的训练材料。历史项包括 v3 至 v12、v13 和 v13b 静态输入、v13 与 v13b 跨作者分区的回答正文。训练项包括 LCCC-base 训练集、Common Voice 三份中文文本、十万篇中文百科以及 [KBX1 的行业训练流](../Expanded-v19.md)。原片段和实际测试窗口（前四字及目标词）必须都未出现，拼写与末词两类任务分别再排除同批重复窗口。v19 跨作者评测另从其样本中排除本轮静态样本。

无法审计 Qwen 等外部预训练模型的全部训练文本、公开词表上游或近义改写。这里的陌生前文特指前四个汉字未连续出现在上述可核验训练文本中。只比较同批配对差异，跨批绝对准确率受领域、拼写难度和分词影响。

## 冻结指标

| 任务 | 命中标准 | 词级样本 | 聚类数 | stage / task / history |
|---|---|---:|---:|---|
| 对话有前文简拼 | 首选 | 2,333 | 1,138 | dialogue-initial-context / all / all |
| 陌生四字前文简拼 | 前九 | 2,893 | 2,041 | initial-context / all / unseen4 |
| 陌生四字前文无按键多字末词 | 前九 | 1,666 | 1,292 | static / tail-multi / unseen4 |

采用原有 THULAC 分词、pypinyin 注音和词长抽样方式。关闭个人学习，开启自动纠错。差值为 v19 减 v13b 的百分点，按来源分层、按上表聚类单元配对重抽样 2,000 次，给出 95% 百分位区间，未校正多重比较。辅助任务全部报告。

| 辅助任务 | 样本量 |
|---|---:|
| 2–4 字有前文简拼、无前文简拼、同目标无按键联想 | 各 8,143 |
| 目标词全拼、漏一键 | 各 8,143 |
| 前四字加目标词的整句全拼、尾词简拼、交替混拼 | 各 8,143 |
| 单字全拼 | 5,141 |
| 补首音节或末音节第二键 | 8,130 / 8,118 |
| 三四字词只输入前两个首字母 | 1,481 |
| 严格过滤末词、其中多字末词 | 7,415 / 4,314 |
| 简拼、多字末词长短前文对照 | 702 / 926 |

## 复核

| 对象 | SHA-256 |
|---|---|
| 原片段 | `7cd4066ec04924a8d4034aeb6fce1d7f9624c6ce0e4417fde727a13d04a472bb` |
| 词界 | `4258bf405ab82e074e9b17a0efa7cec2fe364e0039423e40aaf8905a8911a00a` |
| 重叠审计 | `b185e149033ff98b50ec7343ea6c617993dbb9022fc22bccd3f6f509ff1f6179` |
| 最终任务 | `54531e5508490769e570f4bab587f0c7f83c7d09792bfa716e32a329c5a39045` |
| [脚本](../../Tests/Regression/v19_holdout.py) | `45537b65e8d322ab91950ec92304063cf557f8e7df4e876201fe4e4ce316e672` |
| [v13b 工具](engine-v13b-blind-hashes.tsv) | `1a22a22132211a352f7dc121e3cff77a48fab2231777b4b52ac4c01337250f6c` |

使用 Python 3.13.3、zstd 和此前的训练及评测缓存。准备阶段可用 `--fetch` 下载新来源。正式回放要求目标目录为空，校验 v13b 基线以及回放前后脚本和模型指纹。预注册在本地完成，无第三方时间戳。

```sh
python3 -B Tests/Regression/v19_holdout.py --prepare --fetch
python3 -B Tests/Regression/v19_holdout.py --baseline-dir build/v13b/frozen --current-dir build/v19/frozen
```
