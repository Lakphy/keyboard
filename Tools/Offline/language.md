# 语言模型的离线复现

普通构建直接使用 `Data/Language` 中的部署文件。完整重训涉及公开语料、教师模型和不同版本的候选提取器。先恢复私有归档，再在独立的工作副本操作，避免改写正在使用的模型。下列命令均从项目根目录运行。

## 恢复与校验

[语言清单](language.txt)覆盖训练材料、检查点、历代模型和历史专用代码。[评测清单](language-eval.txt)单独保存公开研究输入，包括作者回放使用的公开问答压缩片段。该组不能用于训练。实验候选版本单列于[实验清单](experiments.txt)。原文、教师分数及评测输入仅供本地复核，请勿把私有快照、恢复目录或离线包公开分发。各来源的署名、许可及用途见[第三方说明](../../THIRD_PARTY_NOTICES.md)和相应的评测协议。

```sh
python3 -B Tools/Offline/archive.py verify --group language
python3 -B Tools/Offline/archive.py stage --group language
python3 -B Tools/Offline/archive.py restore --group environment
```

`stage` 从归档取得原料，并将独立工作副本放到脚本预期的 `build/` 路径。要重做独立评测或检查实验版本，再分别执行 `stage --group evaluation`、`stage --group experiments`。训练命令可能更新工作副本中的中间产物，重新核验原件应使用归档中的 SHA-256 和部署版本。

按[环境说明](environment.md)建立 `train` 和 `expert` 两个环境。下面使用 `offline` 包装每条离线命令，限制向外建立 IP 连接。原始脚本中的 `--fetch` 仅用于联网准备，离线运行时应省略。

```sh
offline() { Tools/Offline/run.sh "$@"; }
. build/offline-env/train/bin/activate
offline make app
offline python3 -B Tools/Offline/model_check.py
```

### 从检查点和训练材料核对七个部署文件

| 目标文件 | 归档输入和核对方法 |
|---|---|
| `context.kbc`、`Context.mlmodel` | 把 `build/context/{checkpoint.pt,words.pt}` 与训练脚本复制到临时项目，在其下建立 `Data/Language`，运行 `Context/export.py`。两个文件的模型标识应匹配。 |
| `domains.kba` | 使用 `InitialsGrammar/extend.py` 读取 `build/v12/frozen/domains.kba` 和 `build/v4/topics.bin`，从 KBA1 导出 KBA2。 |
| `expert.kbe` | `Expert/pack.py` 读取 `build/v19/expert` 中的权重、隐状态和投影矩阵，附上模型来源信息。 |
| `memory.kbm` | 将 `build/v19/memory` 中的 `chars`、`terms` 和 `checkpoint.pt` 交给 `Memory19/train.py` 的 `Model` 和 `export`。原训练在 MPS 上计算门控权重，复验时模型也须在 MPS 上。CPU 重新量化时可能有字节差异。 |
| `fusion.kbf` | 用 `v13/rebuild/fusion.kbf` 的 KBF2 和 `v12/fusion/fusion.kbf` 的 KBF1 重新打包 KBF3。 |
| `mix.kbj` | 用 `v19/fusion` 中的特征与教师候选、`v19/qwen/teacher-scores.tsv` 重训 3,000 步，再比对导出字节。 |

本机已从上述输入逐字节核对这七个文件。千问打分清单另用 `Tools/Language/LocalQwen/check.py` 校验，含 20,000 组前文、142,817 个候选。完整再训练会受浮点精度、硬件、工具链和并行归约顺序影响。需要发布版原始字节时请使用校验通过的部署文件。

另外两项独立验证从原始输入复算，不要求事先生成训练副本。先还原 `language` 组，再运行下列命令。

```sh
offline Tools/Offline/retrieval_check.sh
offline Tools/Offline/neural_check.sh
```

第一项用 LCCC、简体百科和六份行业文本片段重建 `expanded.kbx` 与 `recall.kby`。第二项用训练时的 Swift 抽取器源码、v9 冻结资源和 2,211,281 个样本位置重训 `neural.kbn`。当前源码的候选生成规则会随开发变化，复现这一代权重时要使用归档的抽取器。三项输出均与本次部署文件逐字节一致。

## 重建训练流和索引

以下步骤会更新工作副本中的 `Data/Language`。保持 `Data/pinyin.tsv` 和 `Data/Language/initials.tsv` 为配套版本。词表重建还需恢复 `lexicon` 组。

```sh
offline python3 -B Tools/Language/corpus.py
offline python3 -B Tools/Language/articles.py
offline python3 -B Tools/Language/conversation.py
offline python3 -B Tools/Language/build.py
offline python3 -B Tools/Language/continuations.py
offline python3 -B Tools/Language/continuations.py --links
offline python3 -B Tools/Language/topics.py
offline python3 -B Tools/Language/initials.py
offline python3 -B Tools/Language/written.py
offline make app
```

只复核打包时，可用归档的 `counts.bin` 和 `zh.txt` 跳过前两步，给两次 `continuations.py` 及 `topics.py`、`initials.py` 加上 `--reuse`，分别复用 `follow.bin`、`links.bin`、`topics.bin`、`weights`。Google Books 的单个固定分片是早期实验，单独运行 `offline python3 -B Tools/Language/books.py --offline`。另外两份未完成的分片下载与产品训练无关。

本机在隔离目录复用了这些统计文件与权重。重新生成的 `conversation.tsv`、`spoken.tsv`、`contexts.kbl`、`next.kbw`、`links.kbt`、`topics.kbs`、`initials.kbr`、`written.kbt` 均与部署版本逐字节一致。书面语模型由 `tables_check.py` 按原规则从历史计数选出相邻词。这项检查未重新执行语料计数或神经网络训练。

## 分阶段重训

各阶段默认使用当前检出的部署模型及冻结基线，便于独立比较。新训练结果应单独核对。下列带有 `export.py` 或 `train.py` 的命令可能覆盖工作副本中的检查点或导出文件，先完成上面的导出复验。

```sh
# 简拼与续词的线性系数输出到终端
offline python3 -B Tools/Language/InitialsRanker/train.py
offline Tools/Language/NextRank/train.sh

# 神经简拼排序和上下文模型
offline python3 -B Tools/Language/NeuralRank/train.py
mkdir -p build/neural
offline python3 -B Tools/Language/NeuralRank/samples.py build/neural
offline python3 -B Tools/Language/Context/train.py
offline python3 -B Tools/Language/Context/words.py
offline python3 -B Tools/Language/Context/export.py

# v12 和 v13 的简拼校准、通用续词排序与扩展召回
offline python3 -B Tools/Language/InitialsGrammar/train.py build/rank12/jieba-dict.txt
offline python3 -B Tools/Language/InitialsGrammar/extend.py build/domains.kba
offline Tools/Language/ContinuationFusion/train.sh build/continuation-fusion build/v10/frozen
offline Tools/Language/Recall/train.sh build/recall build/v12/frozen

# v19 行业索引和独立 MSIME 教师
offline Tools/Language/Expanded/train.sh
d=build/v19/expert
expert=build/offline-env/expert/bin/python
offline "$expert" -B Tools/Language/Expert/project.py "$d"
offline "$expert" -B Tools/Language/Expert/distill.py "$d"
offline "$expert" -B Tools/Language/Expert/factor.py "$d"
offline "$expert" -B Tools/Language/Expert/pack.py "$d" "$d/repacked.kbe"

# v19 字词记忆和教师蒸馏，OUT 必须是新目录
offline make app
offline env PYTHON=python3 OUT=build/v19/rebuild WORKERS=4 Tools/Language/Fusion19/rebuild.sh
```

`build/v19/qwen/runtime` 已备有对应 Apple Silicon 的本地评分程序和权重。需要重编时，在独立工作副本将已有 `runtime` 移到新的保留路径，再运行 `offline Tools/Language/LocalQwen/prepare.sh`，使用同目录的模型、头文件和库归档。只复验融合层时，可把 `build/v19/fusion/{features,teacher.tsv}` 复制到新目录，运行 `offline python3 -B Tools/Language/Fusion19/train.py 新目录 build/v19/qwen/teacher-scores.tsv`。训练路径和各版本限制见[扩展索引](../../Docs/Expanded-v19.md)、[教师投影](../../Docs/Expert-v19.md)、[融合训练](../../Docs/Training-v19.md)和[本地千问](../../Docs/Qwen-v19.md)。

## 历史版本与边界

- 早期拼音基线在 `build/association/baseline`，v0.9.4 在 `build/rime/base`，对应提交 `91d8b38`。v4、v5 的 `base` 和 `frozen` 保留发布标签之外的对照。v7 至 v9 的 `base` 是各轮比较时的上一代模型。v9 的旧 Swift 模块若需重建，在 `build/v9/basesrc` 用本地 Swift 工具链执行 `swift build -c release`。
- v9、v10、v12、v13、v13b 和 v19 的 `frozen` 目录保留模型与旧程序。v10 另有 `installed` 版。v10、v12、v13、v19、v26 的 `old` 目录是跨版本计时及回放直接需要的 Swift 模块，须匹配编译器和系统架构。v26 作者回放复用 v19 公开评测分片，参阅[个人学习评测](../../Docs/Personal-v26.md)。
- 不同轮次的评测集有排重和分区依赖。按[早期盲测](../../Tests/Regression/blind.md)、[扩展盲测](../../Tests/Regression/holdout.md)、[v5 协议](../../Tests/Regression/v5.md)和各代 `Docs/Benchmarks` 计划指定相应冻结目录。Rime 对照的三个已固定版本的安装包和本地探针在 `build/v10/eval/rime`。需要重新编译探针时运行 `offline Tests/Regression/v10_rime.sh`，脚本只解包，不安装输入法。
- LCCC、Common Voice、维基百科、IndustryCorpus 和 Google Books 按项目实际使用的文件或压缩前缀保存。归档不覆盖未使用的完整上游数据集，也不包含第三方教师厂商未提供的完整预训练语料。临时分词结果、候选矩阵等可再生成。原用户的个人学习数据、输入日志和签名密钥不在归档内。旧版性能时间、当前用户学习状态和分发签名不能仅靠训练归档复原。
