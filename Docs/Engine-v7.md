# keyboard 第七轮引擎评测

对照版本为 [keyboard v0.10.0](Engine-v6.md)（`66020d7`）。两个版本各用自己的 Release 二进制、词典和配套模型。本轮最直接的改善是让合法混拼和可能的纠错结果同时出现在前两位。自然语料里的整词续写仍然很难，提升主要集中在新闻和应用描述。所有推断在本机完成，未接入大语言模型。

[输入示例](Usage.md#用首字母选词) · [新增留出集明细](Benchmarks/engine-v7-extra-summary.tsv) · [历史回归](Benchmarks/engine-v7-v5-summary.tsv) · [逐轮耗时](Benchmarks/engine-v7-timing.tsv) · [数据来源和许可](../THIRD_PARTY_NOTICES.md)

## 从源码到实际改动

| 查阅的实现 | 对 keyboard 的影响 |
|---|---|
| [librime 音节图](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/algo/syllabifier.cc#L93-L150)、[译码器](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/gear/script_translator.cc#L552-L563)区分正常和纠错路径，限制纠错候选。[雾凇拼音](https://github.com/iDvel/rime-ice/blob/main/rime_ice.schema.yaml#L372-L392)也提示了缩写与纠错的冲突 | [拼写纠错](../Sources/KeyboardPinyin/SpellingCorrection.swift)记下多按字母或换序的位置。先确认这个字母能独立充当声母，再比较两条路径得到的上文增益。只有频次、置信度和前文证据均足够，才能调换顺序。前两键换序另做校验，保留回车原文与删除回退 |
| [拼写运算](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/algo/calculus.cc#L228-L249)派生缩写，[Poet](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/gear/poet.cc)沿候选图保留不同历史 | [编译词典](../Sources/KeyboardPinyin/IndexBuilder.swift)时，只为与补充词表重码的低频三四字词生成单音节补拼。每个词最多新增四个编码，已有读音在前。[查表](../Sources/KeyboardPinyin/Lexicon.swift)时只允许这种补拼覆盖整段按键，避免在长句中引入虚假词界 |
| [用户词典](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/dict/user_dictionary.cc#L437-L507)结合使用次数和逻辑时间。[万象上下文调频](https://github.com/amzxyz/rime-wanxiang/blob/5d9b3a973c8ed64465bafb2154d6dc4f919315cf/lua/wanxiang/user_predict.lua)优先用较长上文，并在已有候选中重排 | [同码学习](../Sources/KeyboardPinyin/LearningStore.swift)记录上次改选的位置。[前文学习](../Sources/KeyboardPinyin/ContinuationMemory.swift)分开计算直接确认和长上文的后缀命中。用全拼确认过的词可以参与单独的简拼和句尾简拼排序。用户自己添加的短语优先 |
| [Octagram](https://github.com/lotem/librime-octagram/blob/57d18b9f58e5284bd891d559f6bdd16cf60341e9/src/octagram.cc#L104-L163)区别对待完整和部分匹配。[预测插件](https://github.com/rime/librime-predict/blob/920bd41ebf6f9bf6855d14fbe80212e54e749791/src/predictor.cc)根据提交与编辑事件维护历史 | [搭配查询](../Sources/KeyboardPinyin/WordLinkIndex.swift)限制在紧邻的两个或三个汉字。已有简拼时允许退回两字匹配，三字样本越充分，短匹配权重越低。没有按键时只接受三字匹配，还要求已有至少四字前文、原话题模型有信号且会话证据较弱。标点和移动光标后沿用会话清理规则 |

沿用 Swift 解码和本机词典格式。本次只借鉴设计，没有移植这些仓库的代码、预编译模型或词表，也没有测试某一套 Rime 方案或 Apple 拼音的准确率。

## 上轮暴露的问题

### 一串拼写有两种读法

用打包资源在独立的 macOS `NSTextView` 和真实 `InputSession` 中逐键输入，关闭学习，先用空格确认前文，再输入第二段。共 33 组上屏和 4 组续词检查通过。测试使用临时目录，没有读入个人学习文件。

| 输入 | 单独打时的首选 | 先确认的上文 | 再输入时的首选 |
|---|---|---|---|
| `youyjian` | 有意见 | 发送 / 大家都 | 邮件 / 有意见 |
| `ygongzuo` | 有工作 | 找份 | 工作 |
| `dshanghai` | 到上海 | 我想去 | 上海 |
| `hguangzhou` | 回广州 | 刚到 | 广州 |
| `wshuijiao` | 我睡觉 | 早点 | 睡觉 |

没有上文时，上轮五个纠错目标均在第二位。数字 2 可直接改选，回车仍保留拼写。下表要求候选一次完整上屏。模拟误拼和同码枚举不代表用户真实意图。

| 任务 | 计分 | v0.10.0 | 本轮 |
|---|---|---:|---:|
| [8,199 个单次编辑](../Tests/Regression/correction.py) | 首选 | 5,509 | 5,539 |
| [1,000 个既有留出误拼](../Tests/Regression/correction_holdout.py) | 首选 | 553 | 566 |
| [2,980 组同码](Benchmarks/engine-v7-aliases.tsv)中的合法混拼 | 首选 | 2,735 | 2,735 |
| 同一批中的纠错目标 | 前二 | 947 | 2,087 |
| 同一批中的纠错目标 | 前五 | 2,707 | 2,707 |

两套测试的 808 和 2,000 个正常输入首选均无变化。首选增益集中在换序。留出集漏键仍仅命中 58/200。2,980 组同码里，纠错目标在无前文时的首选均为零。前二覆盖从 31.78% 到 70.03% 体现的是更容易选到备选项。

### 低频词与长句相互干扰

[上轮的 235 组低频词](../Tests/Regression/spoken.py)仅打原有简拼仍未回到前五。现在每组至少有一种补全单个音节的方式可以回到前五，其中 202 组可回到首选。按所有 724 种补拼分别计分，首选 3 → 357，前五 4 → 639。例如 `bdoux` 选「北斗星」，`lhzuo` 选「猎户座」，`xcsuo` 选「线程锁」。

早期实验允许这些词参与句中切分。旧语料的交替混拼新增 4 条首选，丢失 16 条。例如「哇塞要是可以」会被识别成「哇三要素可以」。分别更换程序、词典和统计模型后，确认问题来自新增的词典路径。限制到整段拼写后，旧语料与新增留出集上的交替混拼首选均无得失。

### 同码偏好与全拼迁移

学习默认关闭。开启后，连续两次为同一拼写改选同一个词，足以替换已经积累到最高权重的旧首选。中间输入其他拼写不会被当作改回旧词。持久化只增加一个可选的位置编号和直接匹配权重，文字保存范围不变。第 6 代旧记录保留总分，最后一次直接命中的记录只恢复一次直接证据。

前文匹配使用最近 2–4 字的完整键。直接证据按 256 次确认减半，至少达到 1.8 且领先同组对手 15% 才能提到首位。较长上文的后缀命中不能冒充直接确认。例如两次在「输入法」后单独确认「参考」，可以影响之后的 `ck` 和 `shurufack`。该规则只移动读音匹配的词，不生成新候选。

[模拟回放](../Tests/Regression/learning_adaptation.swift)每次先预测，再记录。以下为首选命中次数，不使用个人输入。

| 模拟行为 | 次数 | 旧版 | 本轮 |
|---|---:|---:|---:|
| 每 10 次切换偏好 | 1,000 | 702 | 801 |
| 每 50 次切换偏好 | 1,000 | 942 | 961 |
| 每 10 次临时改选 1 次 | 1,000 | 899 | 899 |
| 每 20 次临时连续改选 2 次 | 1,000 | 899 | 849 |
| 固定种子，约 10% 随机改选 | 10,000 | 8,922 | 8,887 |

连续两次临时改选也可能触发切换。用户若常在两个同码词间来回切换，固定快捷词更可控。

## 新增留出集

沿用 [v5 的公开来源与抽样规范](../Tests/Regression/v5.md)。使用未被上轮抽取的 83 组 SmoothConv 录音，以及 C³、TNEWS、IFLYTEK 的剩余对话和文档。来源相同，样本单元分离。先冻结抽样、分词、自动注音、历史及训练文本排重和任务清单，再测两个版本。没有把留出集写回词库或用来拟合系数。公开语料的自动分词和多音字可能有误，常见词和短片段仍可与训练材料重叠。

6,550 个抽样片段经排重、词界和前文长度筛选后，得到 5,703 个末词位置与 4,910 个不重复的 6–8 字连续输入目标。连续输入目标另做整段排重。简拼和整句共用这些目标，不能把各行分母相加。全部关闭学习，按原文完全一致且一次能完整上屏计分。

首次评测和旧回归并行。依据旧回归中发现的句中补拼问题修正词典后，对同一份留出集做了复测。以下是最终复测，同时保留[初测统计](Benchmarks/engine-v7-extra-first.tsv)与[初测指纹](Benchmarks/engine-v7-extra-first-hashes.tsv)。两个版本的初测和复测中，单独简拼与无按键续词的命中数相同。交替混拼的新版首选从初测 617 恢复到 623，句尾简拼从 1,096 变为 1,095。

| 任务 | 样本 | 首选旧 → 新 | 前五旧 → 新 | 首选差值，百分点 | 95% 区间，百分点 |
|---|---:|---:|---:|---:|---:|
| 有前文，单独打首字母 | 4,910 | 2,252 → 2,256 | 3,362 → 3,363 | +0.081 | −0.099 至 +0.254 |
| 无前文，单独打首字母 | 4,910 | 1,147 → 1,147 | 2,406 → 2,406 | 0 | 0 至 0 |
| 整句全拼 | 4,910 | 2,277 → 2,277 | 3,446 → 3,446 | 0 | 0 至 0 |
| 整句前四字全拼，末词只打首字母 | 4,910 | 1,091 → 1,095 | 1,825 → 1,825 | +0.081 | −0.021 至 +0.201 |
| 整句全拼与首字母交替 | 4,910 | 623 → 623 | 1,107 → 1,107 | 0 | 0 至 0 |
| 无按键，预测末词 | 5,703 | 625 → 633 | 1,352 → 1,352 | +0.140 | +0.018 至 +0.268 |
| 其中多字词 | 3,204 | 118 → 128 | 346 → 354 | +0.312 | +0.127 至 +0.519 |
| 其中训练材料未见末四字上文的多字词 | 1,590 | 64 → 68 | 174 → 180 | +0.252 | +0.060 至 +0.515 |

配对差值按来源分层，以录音、对话或文档为单位重抽样 2,000 次。区间没有校正多重比较。归档表中未计算区间的空字段显示为 `NA`。首字母的两项改善都很小，区间包含零。有上文的单独简拼首选率 45.95%，无上文为 23.36%，这主要是先前版本已有的能力。

多字续词的十次首选新增中，新闻占七次，应用描述占三次，口语与考试对白持平。全部末词有两次损失，分别来自考试对白和应用描述。纯续词首选仍只有 11.10%，多字词为 4.00%。前五覆盖也没有全面提升。下一轮优先检查聊天里单字和整词竞争、词界判错及口语覆盖。

[来源与排重数量](Benchmarks/engine-v7-extra-coverage.tsv) · [完整分组、得失和置信区间](Benchmarks/engine-v7-extra-summary.tsv) · [数据和程序指纹](Benchmarks/engine-v7-extra-hashes.tsv)

## 旧语料回归

这一组用于开发、定位和选择算法，不能作为独立盲测。个人续词回放测的是上屏后续词，和同码选词的模拟测试分开计分。

| 任务 | 样本 | 首选旧 → 新 | 前五旧 → 新 |
|---|---:|---:|---:|
| 有前文的简拼 | 14,246 | 7,313 → 7,343 | 10,224 → 10,227 |
| 整句句尾简拼 | 11,547 | 3,183 → 3,188 | 4,946 → 4,947 |
| 交替混拼 | 11,547 | 2,055 → 2,055 | 3,302 → 3,302 |
| 整句全拼 | 11,547 | 6,012 → 6,012 | 8,570 → 8,570 |
| 末词 | 15,030 | 1,951 → 1,964 | 3,927 → 3,953 |
| 其中多字词 | 8,358 | 433 → 452 | 1,078 → 1,112 |
| 个人续词时序回放 | 19,941 | 2,331 → 2,331 | 5,497 → 5,490 |
| 词典长词补全 | 4,297 | 3,789 → 3,788 | 4,091 → 4,091 |

[整句明细](Benchmarks/engine-v7-sentences.tsv) · [v5 分组结果](Benchmarks/engine-v7-v5-summary.tsv) · [回归指纹](Benchmarks/engine-v7-v5-hashes.tsv)

## 运行开销与验证

在同一台 M1 Pro 上交替执行两套 Release 命令行程序，每个模式先各预热一次，再取九轮分位数的中位数，每轮 4,560 次查询。单位为微秒，计时不含启动、跨进程通信、界面绘制和刷新。下表来自回归和训练任务结束后的单独测量。

| 任务 | P50 旧 → 新 | P95 旧 → 新 | P99 旧 → 新 |
|---|---:|---:|---:|
| 普通逐键 | 16 → 16 | 77 → 79 | 120 → 121 |
| 带前文逐键加一次续词 | 51 → 52 | 112 → 114 | 169 → 166 |
| 仅续词 | 8.38 → 8.25 | 12.29 → 12.17 | 21.62 → 21.04 |
| 带个人历史的续词 | 12.33 → 12.29 | 19.17 → 19.00 | 31.46 → 30.67 |

逐键 P95 各增加 2 微秒。小差异容易受缓存和系统负载影响。另行执行 `make verify`，13 项发布脚本测试、295 项 Swift 测试、IMKServer 自检和 48 轮跨帧交互均通过。25,000 组 j/q/x 后 v 与 u 的候选和消耗长度一致，38,727 组笔顺编码通过。

### 数据重建

在[既有中文维基百科语料](../THIRD_PARTY_NOTICES.md#跨词关联数据)的十万篇文章上重新统计。训练工具按连续汉字段独立分词，整词计四份证据，跨词组合计一份。保留两字或三字前缀后的二至四字词，使用原来的折扣、过滤和量化。只保存运行时能查到的记录，去掉 408,821 条单字和跨距记录，节省 16,780,784 字节。新增 `written.kbt` 含 820,626 个键，占 38,089,206 字节。另有拼音索引增加 407,333 字节。文件按需映射，磁盘体积不等于常驻内存。

常规构建直接使用已生成的模型。可选的离线重建需要 Python、PyArrow、Clang++ 与小端主机。两次生成的文件逐字节一致。模型缺失或头部损坏时忽略本表，其他排序保持可用。诊断中的模型代次为 7。

```sh
python3 -B Tools/Language/articles.py --fetch
python3 -B Tools/Language/written.py
shasum -a 256 Data/Language/written.kbt
# 2069c8645ad96918295c026efca26ff36fe3c67430444486dd3662252f13c2ec
```

### 复测

先按 [v5 说明](../Tests/Regression/v5.md)准备好本机评测缓存。在旧版本构建目录中冻结 `keyboard-tool`、`pinyin.kbd` 和同目录的五个旧模型，将 `OLD` 设为该目录。每次评测使用空的输出目录。脚本会拒绝覆盖旧报告。不要将新模型放入旧目录。

```sh
make verify
python3 -B Tests/Regression/v7_extra.py --prepare --fetch
python3 -B Tests/Regression/v7_extra.py --baseline-dir "$OLD" --output build/v7/report
python3 -B Tests/Regression/v5.py --baseline-tool "$OLD/keyboard-tool" \
  --baseline-index "$OLD/pinyin.kbd" --baseline-model "$OLD/contexts.kbl" \
  --tool .build/release/keyboard-tool --index build/pinyin.kbd \
  --model build/contexts.kbl --output build/v7/history
for task in correction correction_holdout correction_aliases sentences continuation_stems; do
  python3 -B "Tests/Regression/$task.py" --baseline-dir "$OLD"
done
python3 -B Tests/Regression/spoken.py --previous-index "$OLD/pinyin.kbd"
python3 -B Tests/Regression/engine_timing.py --baseline-dir "$OLD"
git show v0.10.0:Sources/KeyboardPinyin/LearningStore.swift >build/v7/old-store.swift
for store in build/v7/old-store.swift Sources/KeyboardPinyin/LearningStore.swift; do
  xcrun swiftc -O -swift-version 6 -parse-as-library "$store" \
    Tests/Regression/learning_adaptation.swift -o build/v7/replay
  build/v7/replay
done
```
