# 离线拼音联想和续词的首版基线

**当前版本请看[v19 引擎和独立盲测](Engine-v19.md)。** 本页保留上一轮对照数据，并同步更新重建命令。后来核对发现，固定测试文件和训练文件虽然分开，7000 个抽样片段中有 6994 个也在训练流中出现。因此下文的 LCCC 数字仅供追踪相同任务的版本变化。

[使用方法](Usage.md#上屏后的联想) · [开发与验证](Development.md) · [来源及许可](../THIRD_PARTY_NOTICES.md)

输入 `woxqbj` 时，keyboard 可以把中间的简拼拆成「想去」和「北京」，让「我想去北京」排在首位。先上屏「打开」再打 `wx` 时，前文也会参与「微信」与「玩笑」的排序。只输入「今天」并确认后，稍停就能直接选「天气」。

这一版使用本地统计模型。它不调用大语言模型、联网服务或系统私有词库。下面的测试比较同一台 Mac 上的 keyboard 0.9.3 和这次开发版。没有与所有输入法统一评测，不能据此断言达到行业最高准确率。

## 实测结果

### 公开对话

[LCCC-base](https://huggingface.co/datasets/thu-coai/lccc) 的 train 用于统计，valid 用于权重和取舍实验。test 从未进入统计脚本或词条生成器。对 test 去重后，按固定哈希排序取两批各 1,500 个不重叠短句。首批结果用于检查迭代，第二批在最终参数确定后才评分。

| 测试任务 | 0.9.3 首选 | 开发版首选 | 开发版前五 | 开发版前九 |
| --- | ---: | ---: | ---: | ---: |
| 首批整句 | 769/1,500 | 1,144/1,500 | 1,331 | 1,334 |
| 第二批整句 | 724/1,500 | 1,108/1,500 | 1,326 | 1,329 |
| 首批末字有拼音、有前文 | 625/1,125 | 1,034/1,125 | 1,110 | 1,117 |
| 第二批末字有拼音、有前文 | 623/1,121 | 1,019/1,121 | 1,104 | 1,112 |
| 首批末字无拼音 | 不支持 | 515/1,500 | 812 | 892 |
| 第二批末字无拼音 | 不支持 | 476/1,500 | 761 | 849 |
| 首批末双字词无拼音 | 不支持 | 105/755 | 205 | 257 |
| 第二批末双字词无拼音 | 不支持 | 100/768 | 193 | 234 |

合并两批，整句首选从 **49.8% 提高到 75.1%**。824 句由错变对，65 句由对变错。末字给定拼音和正确前文时，首选从 55.6% 提高到 91.4%。去掉前文后，两版末字首选相同。无拼音时，原句最后一个双字词前九命中仅 491/1,523，约 **32.2%**。开放式续词仍是最明显的短板。

- 限 4–10 字纯汉字短句。以 0.9.3 词表自动注音，单字读音唯一或占比至少 98%，且不能与命中的词组读音矛盾。偏向常用字，仍可能存在注音误差。语料原有的口语、错别字和专名也会影响精确匹配。
- 末字消歧只取有其他较常见同音字的子集。测试使用给定的正确前文，没有把前面可能输入错误的影响算进去。
- 续词只认原句末字或末双字。双字组合须在旧词表中，但没有人工分词。其他自然表达也会算错。任务之间有重叠，不能把不同任务的样本数相加当作独立请求总数。
- 测试数据与训练数据来自同一数据源，未做跨语料近重复清查。不能外推到所有写作场景。

### 240 个固定场景

[场景表](../Tests/Regression/association.tsv) 在实现前固定了哈希。初测后检查了办公组退化，收紧了常用词的拆分条件，增加了词间搭配评分。此表用于回归跟踪。

| 任务 | 0.9.3 首选 | 开发版首选 | 开发版前九 |
| --- | ---: | ---: | ---: |
| 有拼音合计 | 154/200 | 166/200 | 194/200 |
| 排除与旧题重复的四个拼写 | 150/196 | 162/196 | 190/196 |
| 无前文 | 136/160 | 143/160 | 155/160 |
| 给定前文的同音对照 | 18/40 | 23/40 | 39/40 |
| 不给拼音的下一词 | 不支持 | 13/20 | 19/20 |
| 不给拼音的补余部分 | 不支持 | 14/20 | 16/20 |

有拼音的 MRR@9 从 0.8342 提高到 0.8875。这个指标取正确候选的名次倒数再求平均，前九没有命中计零。无拼音的 40 题允许预先列出的多个合理答案。这里前九指引擎次序，屏幕宽度可能使实际可见数量更少。

配对消歧仍有局限。要求同一个拼音的两种前文都首选正确时，只有 4/20 对达标，旧版为 0/20。办公和聊天各有一道原首选降到后面，办公从 18/20 变为 17/20，聊天从 20/20 变为 19/20。不能把总命中率理解成每类都有提升。

| 交叉对照 | 有拼音首选，200 题 | 首批对话整句首选，1,500 句 |
| --- | ---: | ---: |
| 旧解码、旧拼音词表 | 154 | 769 |
| 旧解码、新拼音词表 | 157 | 776 |
| 新解码和统计模型、旧拼音词表 | 162 | 1,143 |
| 新解码和统计模型、新拼音词表 | 166 | 1,144 |

替换拼音词表时保持相同的统计模型。模型里的续词索引本身也使用新版词表，因此这组对照衡量替换拼音索引的效果，无法完全隔离训练语料与算法的贡献。

### 性能和交互

Apple M1 Pro，macOS 27.4，Release 构建。每组 4,560 次逐键查询，先预热一轮，交替交换顺序再跑七轮，取各轮分位数的中位数。单位为毫秒。这里不含 AppKit 绘制、跨进程通信和首次冷读。

| 测试 | P50 | P95 | P99 |
| --- | ---: | ---: | ---: |
| 0.9.3 逐键 | 0.010 | 0.021 | 0.030 |
| 开发版逐键 | 0.014 | 0.056 | 0.082 |
| 开发版带前文转换并额外查一次续词 | 0.030 | 0.073 | 0.109 |

常规逐键 P95 增加 0.035 毫秒。为减少连续输入时的弹窗，客户端会等 155 毫秒再请求续词，继续打字会取消任务。这个等待没有加到按键解码中。

实装后在空白的 macOS 文本编辑文稿用 CGEvent 逐键输入，核对实际文字、选区和面板状态。10 组均符合预期，包括 Tab 加空格得到「今天天气」、Tab 加数字得到「谢谢大家」、连续输入得到「我想喝」「打开微信」，以及普通数字、空格、Esc、全简混拼。自动检查也覆盖了旧版 80 组固定拼音题、英文混排、笔画和 24,942 组 j/q/x 后的 u/v 拼写等价性。

## 技术方案和资料

### 为什么这样解码

- [SunPinyin](https://github.com/sunpinyin/sunpinyin/blob/master/README.md) 的统计回退、[万象拼音](https://github.com/amzxyz/rime-wanxiang/blob/wanxiang/docs/doc/intro.md) 的多阶模型和[拼音输入法实现笔记](https://vlpi.org/log/posts/pinyin-ime/)都讨论了如何把前后文用于组句。旧版动态规划每个位置只保留一条路径。现在先反向计算每个拼写后缀的最低代价，再正向搜索，每个位置最多尝试三种切分。最多 24 个字母时保留八条路径，更长时保留五条。这样可以同时调整多个同音词，也能保留不同断词。
- [Chen 和 Goodman 的平滑方法评测](https://aclanthology.org/P96-1041/)比较了低频和未见组合的估计方法。这里使用一到四阶字符计数，按短历史条件概率加入先验。二、三、四阶的先验强度分别为 800、90、36，计数下限分别为 3、7、12。每项保存条件概率与单字背景概率之比的自然对数，乘 16 后量化成有符号字节。引擎还结合单字先验、词频、拼音完整度、片段首尾和词间搭配。这是加权排序，输出分数不能解释为校准后的概率。
- [KenLM](https://aclanthology.org/W11-2123/)展示了哈希表与紧凑字典树的查询取舍。本项目在 Swift 中实现静态分桶，最多四个汉字编码为一个 64 位键，比较完整键来处理冲突。每条记录占 13 字节，包含键、量化得分和续词偏移。建表、排序与去重都在离线阶段完成。运行时按需映射只读文件并校验范围，模型缺失或头部无效时仍可使用基础词库。
- [chinese-ime-lm 的重排实验](https://github.com/metasequoiaime/chinese-ime-lm/blob/main/reference/README.md)提醒了短串直接命中的价值。这里对无前文且整串已命中最优词的情况跳过二次搜索。常用词内部缺少上下文支持的字符关联降权，避免口语语料压过专业词。用户自定义短语、显式学习、笔画和强制拼写边界仍沿用原先路径。
- [Fcitx libime 的预测实现](https://github.com/fcitx/libime/blob/master/src/libime/core/prediction.cpp)与[上下文辅助拼音输入研究](https://aclanthology.org/D18-1321/)分别提供了续词与跨次输入的思路。这里把带拼音消歧与无拼音建议分开处理。后者取最近一至四字的有效后缀，从预排表读取词条。长历史的单字统计混入较短历史的完整词，结合短语边界、词库后缀和 2,531 对手编搭配。每种前文至多保存 16 个后继，上屏后最多返回九个。
- [微软研究院的拼写纠正工作](https://www.microsoft.com/en-us/research/wp-content/uploads/2016/02/spelling_correction_pinyin.pdf)将按键错误与语言概率分开建模。这次保留原本输入的拼写和分隔符，不引入新的自动改键规则。也没有引入神经生成器、云预测或新的持久化用户历史。

代码入口见 [PinyinEngine.swift](../Sources/KeyboardPinyin/PinyinEngine.swift)、[AssociationModel.swift](../Sources/KeyboardPinyin/AssociationModel.swift) 和 [InputSession.swift](../Sources/keyboard/InputSession.swift)。模型是共享的只读数据。前文由当前客户端的组合会话持有，[v10](Engine-v10.md) 上限为 48 个汉字，各模型查询时只取相关后缀。新的输入、选区和面板版本都会使旧的异步请求失效。

### 词库选择

| 来源 | 处理 |
| --- | --- |
| [Rime 简体拼音](https://github.com/rime/rime-pinyin-simp)、[结巴](https://github.com/fxsjy/jieba)、[pinyin-pro-data](https://github.com/chinese-data/pinyin-pro-data) | 保留原有 317,275 条拼音、字词和词频。额外保留项目自编日常搭配 |
| [THUOCL](https://github.com/thunlp/THUOCL) | 选取 IT、财经、成语和医学中通过类别、文档频率、字集及读音检查的条目 |
| [CLDR 48](https://github.com/unicode-org/cldr-json/releases/tag/48.0.0) 和[行政区划](https://github.com/modood/Administrative-divisions-of-China) | 取简体语言名、地区名和常用地名。淘汰描述性表情标注，限制同音权重 |
| [LCCC-base](https://huggingface.co/datasets/thu-coai/lccc) 和 [Common Voice](https://github.com/common-voice/common-voice) | 统计约 2.11 亿个汉字，含边界在内保留 5,087,026 个统计项。口语短语还经过双向邻接、边界频率与人工筛选 |
| [雾凇拼音](https://github.com/iDvel/rime-ice)、[八股文](https://github.com/rime/rime-essay)、[万象模型](https://github.com/amzxyz/rime-wanxiang/blob/wanxiang/docs/doc/intro.md)、[libime 的预构建数据](https://github.com/fcitx/libime/blob/master/data/CMakeLists.txt) | 调研了词库组织、模型和构建方式。这轮没有直接打包整库或第三方预训练权重。对来源、使用条件、权重标尺和重复项继续逐项核实 |
| [Tatoeba](https://tatoeba.org/en/downloads) | 查看了普通话导出和 CC0 子集，当前可用的 CC0 子集太小，没有纳入 |

主词表新增 10,405 条记录，包括 868 个手编现代词和多音别名。口语增量另含 768 个短语的 769 条读音。合计 328,449 条，沿用原来的 17,990 个汉字。联想索引约 80.6 MiB，应用约 130 MiB。这里的调研覆盖公开可核验的代表项目，无法穷尽市场或验证闭源厂商内部词库。具体版本、授权和改动见[第三方声明](../THIRD_PARTY_NOTICES.md)。

## 复现

日常 `make app`、`make verify` 和输入均不下载语料。训练脚本需要 Python 3.9 或以上、Apple Clang、gzip 以及数 GB 的临时空间。训练文件的来源地址和哈希见 [corpus.py](../Tools/Language/corpus.py)。在仓库根目录按顺序执行以下命令即可重建。

```sh
python3 -B Tools/Lexicon/build.py
python3 -B Tools/Language/corpus.py
python3 -B Tools/Language/conversation.py
python3 -B Tools/Language/build.py
python3 -B Tools/Language/continuations.py
python3 -B Tools/Language/continuations.py --links
# 重建额外语义表需在本地 Python 环境中安装 pyarrow==20.0.0
python3 -B Tools/Language/articles.py --fetch
python3 -B Tools/Language/topics.py
make verify
make bench
```

首版 `contexts.kbl` 的 SHA-256 为 `9b26f5241ae4e64e796bd7dafbbb00c109db11d9e9e93bd26da9035763b6f09c`。在独立目录从相同训练计数重建，模型和口语词表均逐字节一致。本轮文件摘要和续词重建方法见[第二轮评测](Association-v2.md)。

下面的命令从 Git 标签读取对照词表并下载公开测试数据，不读取个人学习文件。评测脚本会检查词表、数据和抽样清单的 SHA-256。公开语料的原句和逐条排序明细只保留在忽略目录。

```sh
d=build/association
mkdir -p "$d/source" "$d/baseline"
git show v0.9.3:Data/pinyin.tsv > "$d/baseline/pinyin.tsv"
curl -fL https://huggingface.co/datasets/silver/lccc/resolve/5bd582fa28cd7143f2f9c852e08e23089d677c44/lccc_base_test.jsonl.gz -o "$d/source/lccc_base_test.jsonl.gz"
python3 -B Tests/Regression/association.py --model build/contexts.kbl --output "$d/manual"
python3 -B Tests/Regression/dialogue.py --model build/contexts.kbl --output "$d/first"
python3 -B Tests/Regression/dialogue.py --reserve --model build/contexts.kbl --output "$d/second"
```

需要旧版对照时，在单独的 v0.9.3 工作树运行 `make app`，给上述三个评测命令添加 `--baseline-tool 旧工作树/.build/release/keyboard-tool --baseline-index 旧工作树/build/pinyin.kbd`。交叉测试使用同样的参数，替换拼音索引路径。旧版没有无拼音预测能力，表格中将对应列留空。
