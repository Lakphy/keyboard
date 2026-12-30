# keyboard 第八轮引擎评测

对照版本为 [v0.10.1](Engine-v7.md)（`057a657`，构建号 19）。本轮改善最明显的是漏键纠错。有前文的简拼、整句末尾的简拼也有改善。没有输入提示时，多字续词首选仍然困难，比旧版少命中 4 次。以下均为同机两套 Release 引擎的配对结果，没有把 Apple 拼音或某个 Rime 配置当作参赛引擎。

[上手示例](Usage.md#用首字母选词) · [盲测分组与区间](Benchmarks/engine-v8-blind-summary.tsv) · [数据与程序指纹](Benchmarks/engine-v8-blind-hashes.tsv) · [逐轮耗时](Benchmarks/engine-v8-timing.tsv)

## 从 Rime 源码到 keyboard

| 参考实现 | 本轮改动与边界 |
|---|---|
| [librime 上下文翻译](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/gear/contextual_translation.cc#L9-L71)把消耗位置和类型相同的候选放在一起排序。[Octagram](https://github.com/lotem/librime-octagram/blob/57d18b9f58e5284bd891d559f6bdd16cf60341e9/src/octagram.cc#L104-L163)区分匹配强弱与句尾。 | [整句解码](../Sources/KeyboardPinyin/SentenceDecoder.swift)允许词尾的 2–4 个首字母跨原先的词界重新查词。跨词时，句内至少需要两个已解出的前文字。三四字简拼还要达到最低分，前文不足四字时提高门槛。失败时走原词界。保留原首选供改选，保持消耗长度。 |
| [librime 拼写纠错](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/dict/corrector.cc#L80-L145)核对删除位置，[Poet](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/gear/poet.cc#L270-L296)筛选路径。[雾凇拼音](https://github.com/iDvel/rime-ice/blob/1b6b7d8f02889df9a7fb17e6597bcb4b3835c8f9/rime_ice.schema.yaml#L372-L392)讨论了误拼和简拼的冲突。 | [纠错](../Sources/KeyboardPinyin/SpellingCorrection.swift)保存漏键位置，区分开头漏键、音节不全和拼成其他短语三种情形。已有完整短语时，比较等长汉字串的词频先验与上下文得分，原短语越可信，改动首选需要的优势越大。 |
| [librime-predict 数据构建](https://github.com/rime/librime-predict/blob/920bd41ebf6f9bf6855d14fbe80212e54e749791/tools/make_predict_data/src/main.rs)按前缀聚合、去重、限制候选数。[rime-predict-zh 的构建说明](https://github.com/kenspc/rime-predict-zh/blob/bfacc145f10f1ed748c32907818857934e88804a/README.zh-Hans.md#L232-L250)说明了接续词的频率排序。[rime-lmdg](https://github.com/ruyuewangzi/rime-lmdg/blob/f8baf8735bcc4cfa9b128d15c7c6e549e2679b42/语法模型构建.py#L100-L145)先分词再估计 n 元语法。 | [离线编译](../Tools/Language/rank.cpp)把独立成词次数、片段末尾出现次数和基础权重分开平滑，限制前四项竞争首选。其余位置按词长分别重排。出现至少一万次的前文保留原始列表，避免把常用搭配从前九挤出去。在线仍读取最多九项。 |
| [librime 用户词典](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/dict/user_dictionary.cc#L623-L643)结合确认次数与时间衰减。[万象](https://github.com/amzxyz/rime-wanxiang/blob/5d9b3a973c8ed64465bafb2154d6dc4f919315cf/lua/wanxiang/user_predict.lua#L328-L338)区分选择、首位与候选历史。 | [同码学习](../Sources/KeyboardPinyin/LearningStore.swift)区分依靠连续改选而上位的词和靠日常使用积累的词。如果下一次又选回原词，暂缓额外提权，保留正常频次和衰减。记录只多一个可选状态值，旧文件可读。 |

沿用本项目的 Swift 引擎、原有训练语料和二进制格式。没有移植以上仓库的代码、词表或模型。输入和学习在本机完成，不使用大语言模型。没有读取个人打字内容做测试。

## 独立盲测

[评测脚本](../Tests/Regression/v8_holdout.py)先固定抽样、分词、排重和注音，生成任务清单 `b1b20078…aaf294c8`。完成旧回归和应用检查后冻结新版程序、索引和模型，再跑一次新任务。评测前后核对文件指纹，本轮未根据盲测结果重新调参。

- [OCNLI](https://github.com/CLUEbenchmark/OCNLI/tree/b53efdee17257a5c33993cf6fcf8ffff0497ea0e) 取电话、电视、文学、新闻、政务五类的原始前提句。文件名中的 train 指原有自然语言推理任务。本项目只用它做本地非商业评估，遵循该数据的 CC BY-NC 2.0 许可。[DuConv](https://aclanthology.org/P19-1369/) 使用开发集对话，不读取知识条目和目标。
- 每个来源至多抽 2,000 个去重片段，合计 11,377 个。完整片段和实际输入的 6–8 字窗口分别与可核验的训练流及历史评测材料做精确排重。去除重复窗口后剩 9,160 个输入意图，另外得到 10,688 个末词任务。两组各行有重叠，不可相加。[各来源筛选数量](Benchmarks/engine-v8-blind-coverage.tsv)
- 上下文简拼使用目标词之前的原文。整句任务输入前四字加目标词，按整段文字准确上屏计分。漏键为将目标词全拼按固定散列删除一个字母，保持上文不变。分词、注音与模拟漏键均可能偏离人的意图。只公布汇总和指纹，原句不随产品或仓库分发。
- 全部关闭学习。前五按排序位置计算，部分上屏仍占位置。配对差值按来源分层，按前提 ID 或整段对话重抽样 2,000 次。电话、电视没有完整录音 ID，跨前提相关性可能使区间偏窄。区间未校正多重比较，未计算的字段记为 NA。

| 任务 | 样本 | 首选旧 → 新 | 前五旧 → 新 | 首选变化，百分点 | 95% 区间，百分点 |
|---|---:|---:|---:|---:|---:|
| 有前文的首字母 | 9,160 | 4,594 → 4,646 | 6,565 → 6,645 | +0.568 | +0.262 至 +0.866 |
| 其中末四字上文未见 | 3,765 | 1,977 → 1,984 | 2,701 → 2,728 | +0.186 | −0.239 至 +0.637 |
| 无前文的首字母 | 9,160 | 2,372 → 2,372 | 4,843 → 4,843 | 0 | 0 至 0 |
| 整句前四字全拼，末词只打首字母 | 9,160 | 2,087 → 2,152 | 3,531 → 3,574 | +0.710 | +0.498 至 +0.928 |
| 整句全拼 | 9,160 | 4,326 → 4,326 | 6,548 → 6,548 | 0 | 0 至 0 |
| 交替混拼 | 9,160 | 1,229 → 1,229 | 2,240 → 2,239 | 0 | 0 至 0 |
| 有前文，目标词全拼正确 | 9,160 | 7,863 → 7,863 | 8,686 → 8,686 | 0 | 0 至 0 |
| 有前文，目标词漏一个字母 | 9,160 | 2,854 → 3,375 | 5,981 → 6,085 | +5.688 | +5.201 至 +6.171 |
| 其中末四字上文未见 | 3,765 | 1,120 → 1,347 | 2,407 → 2,446 | +6.029 | +5.281 至 +6.828 |
| 无按键预测末词 | 10,688 | 1,332 → 1,334 | 2,868 → 2,880 | +0.019 | −0.074 至 +0.104 |
| 其中多字词 | 6,206 | 374 → 370 | 994 → 997 | −0.064 | −0.162 至 +0.016 |
| 其中末四字上文未见的多字词 | 2,206 | 115 → 113 | 305 → 309 | −0.091 | −0.228 至 0 |

有前文的简拼首选从 50.15% 提到 50.72%，六个来源均有净新增。原来命中的 76 项掉出首选，新增 128 项。句尾简拼新增 84 项、损失 19 项，其中政务净增 23 项，新闻净增 20 项，文学少 1 项。陌生上文的简拼首选区间仍跨零。

纯续词的首选率为 12.48%，其中多字词为 5.96%。多字词首选新增 2 项、损失 6 项，和前五一样都没有明确改善。两个指标需和下文的词典补全分开看。没有按键时仍应重点检查多字词召回、单字抢位和口语领域差异。

## 上轮问题复查

### 首字母与词界

早期方案直接合并所有词尾首字母，旧回归会多命中 106 句，但 `woxqbj` 变成「我削铅笔机」，`woxiangksj` 变成「我想跨世纪」。加上前文长度和证据门槛后，旧回归净增 50 句，保住了「我想去北京」「我想看手机」等高频句型。另将 `la` 这一类可独立成音节的编码限制为最多补充一个有强证据的双字候选。在「谈过」后输入 `la`，保留「啦」，随后可选「恋爱」。

[首字母排序](../Sources/KeyboardPinyin/InitialsIndex.swift)增加词典频率的相对权重，减小孤立的字间过渡对整词的影响。跨词过渡贡献上界从 2.4 降到 1.8，已无法进入前九的候选可以跳过昂贵的模型读取。句内路径查重先比最后一个可编码的汉字，再对仍可能相等的路径执行完整字符串比较。

[长词补全](../Sources/KeyboardPinyin/ContinuationLexicon.swift)对没有独立成词记录的三字词头额外收录高频多字词尾。只有上文恰为这三个字、统计前三项能支持词尾开头且词典分歧较小时才可升至首选。「中文输」后的「入」和「入法」属于相容补全。像「输入法」这样可独立成词的词头仍保留原先的首选。

用打包资源在临时目录中创建独立的 macOS `NSTextView` 和应用的 `InputSession`，关闭个人学习。逐键测试 45 组上屏、7 组续词，安装后使用安装目录的资源再次通过。这里直接调用会话逻辑，未覆盖每个第三方应用。还把 8 组易错短句加入 [make verify 的回归脚本](../Tests/Regression/replay_check.py)。

| 实际按键 | 空格上屏 |
|---|---|
| `woxqbj` / `woxiangksj` | 我想去北京 / 我想看手机 |
| `woxiangqkdy` / `wojintianqcs` | 我想去看电影 / 我今天去超市 |
| `yangshitiyukhd` | 央视体育客户端 |
| `zhuanzhushuzihb` | 专注数字货币 |
| `weilemanzutzz` | 为了满足投资者 |
| `ianpan` / `dianao` | 键盘 / 电脑 |
| `niqu` / `chaopao` | 你去 / 超跑 |

### 漏键与正确拼写

[新增的词典压力测试](../Tests/Regression/correction_omissions.py)从符合条件的二至四字词中按固定散列取 5,000 个词。过滤已有纠错集的词和全拼，逐词删除一个字母。高频词来自产品词表，因此覆盖率高于自然语料。保留原始全拼作为对照。[分档结果与指纹](Benchmarks/engine-v8-omissions.tsv)

| 任务 | 样本 | 首选旧 → 新 | 前五旧 → 新 |
|---|---:|---:|---:|
| 新增词典样本漏键 | 5,000 | 1,078 → 1,820 | 3,516 → 3,578 |
| 同批正确全拼 | 5,000 | 4,571 → 4,571 | 4,986 → 4,986 |
| 历史自然片段自动注音 | 70,040 | 37,896 → 37,896 | 53,869 → 53,869 |
| 既有单次编辑 | 8,199 | 5,539 → 5,601 | 7,468 → 7,478 |
| 上轮留出的五类误拼 | 1,000 | 566 → 594 | 862 → 868 |
| 其中漏键 | 200 | 58 → 86 | 157 → 163 |
| 同一编码下的合法混拼 | 2,980 | 2,735 → 2,735 | 2,949 → 2,949 |

新词典漏键集新增 742 次首选命中，原有命中无损失。正确全拼和历史片段的首选、前五、前九均无命中得失。早期允许不等长短语直接替换首位，旧漏键集能达到 98/200，但会影响「你去」等正确输入，最终撤掉这一放宽。

### 同码偏好

[固定节奏回放](../Tests/Regression/learning_adaptation.swift)和[多种子回放](../Tests/Regression/learning_reversals.swift)都先读首选，再记录本次答案。只使用临时目录和模拟词，不读取真实偏好。学习默认关闭。被临时改选挤掉的常用词恢复后，其保留系数从 0.75 调整为 0.85。再次形成稳定新偏好至多需要连续三次确认。[所有模拟数据](Benchmarks/engine-v8-learning.tsv)

| 情景 | 次数 | 首选旧 → 新 |
|---|---:|---:|
| 每 20 次有 2 次连续临时改选 | 1,000 | 849 → 898 |
| 每 10 次改选一次 | 1,000 | 899 → 899 |
| 每 10 / 50 次确实改变偏好 | 各 1,000 | 801 → 801 / 961 → 961 |
| 固定种子约 10% 随机改选 | 10,000 | 8,887 → 8,939 |
| 20 个种子，约 10% 随机改选，稳定偏好 | 80,000 | 71,075 → 71,553 |
| 相同噪声，每 25 次改变偏好 | 80,000 | 65,023 → 64,811 |
| 相同噪声，每 50 次改变偏好 | 80,000 | 68,048 → 67,847 |

若经常在两个同码词之间改变长期偏好，又偶尔临时改选，这套保护会让切换变慢。两组压力测试分别下降 0.265 和 0.251 个百分点。

### 历史语料回归

以下样本在开发期间已经使用，不能充当新盲测。上屏后无按键的续词和带拼写的选词分开计分。个人续词回放是两版按相同顺序逐次学习的比较，和同码词频模拟的学习机制不同。

| 数据与任务 | 样本 | 首选旧 → 新 | 前五旧 → 新 |
|---|---:|---:|---:|
| v5 有前文简拼 | 14,246 | 7,343 → 7,373 | 10,227 → 10,361 |
| v5 句尾简拼 | 11,547 | 3,188 → 3,238 | 4,947 → 5,016 |
| v5 整句全拼 | 11,547 | 6,012 → 6,012 | 8,570 → 8,570 |
| v5 交替混拼 | 11,547 | 2,055 → 2,055 | 3,302 → 3,302 |
| v5 末词 | 15,030 | 1,964 → 1,984 | 3,953 → 3,967 |
| v5 多字末词 | 8,358 | 452 → 457 | 1,112 → 1,110 |
| v5 个人续词回放 | 19,941 | 2,331 → 2,365 | 5,490 → 5,531 |
| v7 有前文简拼 | 4,910 | 2,256 → 2,261 | 3,363 → 3,409 |
| v7 句尾简拼 | 4,910 | 1,095 → 1,119 | 1,825 → 1,844 |
| v7 末词 | 5,703 | 633 → 634 | 1,352 → 1,354 |
| v7 多字末词 | 3,204 | 128 → 127 | 354 → 352 |
| 词典长词补全 | 4,297 | 3,788 → 3,876 | 4,091 → 4,268 |
| 其中三字词头 | 1,427 | 1,013 → 1,102 | 1,225 → 1,402 |

词典补全按每个词头接受任一符合筛选条件的词尾，不等于自然输入中命中指定词尾。三字词头前五净增 177 个，四字词头首选仍丢失 2 个。上轮的 235 个低频词仍可各用至少一种补全一个音节的拼法回到前五，其中 202 个可到第一位。

[v5 分组](Benchmarks/engine-v8-v5-summary.tsv) · [v5 指纹](Benchmarks/engine-v8-v5-hashes.tsv) · [v7 分组](Benchmarks/engine-v8-v7-summary.tsv) · [v7 指纹](Benchmarks/engine-v8-v7-hashes.tsv) · [整句](Benchmarks/engine-v8-sentences.tsv) · [词典补全](Benchmarks/engine-v8-stems.tsv)

## 开销与复测

[配对计时](../Tests/Regression/engine_timing.py)在同一台 M1 Pro 上交替启动两套 Release CLI，每个模式先预热一轮，再取九轮分位数的中位数。每轮 4,560 次查询，单位为微秒，不计启动、跨进程通信、界面绘制和刷新。

| 任务 | P50 旧 → 新 | P95 旧 → 新 | P99 旧 → 新 |
|---|---:|---:|---:|
| 普通逐键 | 17 → 16 | 80 → 75 | 128 → 122 |
| 带前文逐键加一次续词 | 52 → 51 | 115 → 111 | 168 → 163 |
| 仅续词 | 8.21 → 8.25 | 12.29 → 12.33 | 22.54 → 23.12 |
| 带个人历史的续词 | 12.25 → 12.25 | 18.96 → 19.08 | 30.75 → 32.46 |

两种逐键查询的 P95 分别减少 5 和 4 微秒。续词查询 P95 分别增加 0.04 和 0.12 微秒，带个人历史时 P99 增加 1.71 微秒。微秒级差异易受系统负载与缓存影响。

`next.kbw` 沿用 KBW1，记录 1,620,393 个前文，体积从 75,752,496 变为 83,558,977 字节。词典索引增加 2,002 字节。模型按需映射，体积不代表常驻内存。新旧版的其余五份统计模型一致。用同一份已核验的计数重建两次，模型逐字节相同。应用诊断使用 `model = 8`，已有记录按代次保留。

`make verify` 通过 13 项发布脚本测试、303 项 Swift 测试、IMKServer 自检、48 轮跨帧交互、25,000 组 j/q/x 后 v 与 u 等价性验证、38,727 组笔顺核验以及整句和续词回放。

### 复测命令

按 [v5](../Tests/Regression/v5.md) 和 [v7](Engine-v7.md#复测) 准备历史评测缓存，使用 Python 3.10 以上版本。先在 v0.10.1 的独立目录构建，将其 `keyboard-tool`、`pinyin.kbd` 和同目录的六份模型复制到独立基线目录 `$OLD`。用空的输出目录保存结果。应用的日常构建无需下载评测语料或重建模型。

```sh
make verify
python3 -B Tests/Regression/v8_holdout.py --prepare --fetch
python3 -B Tests/Regression/v8_holdout.py --baseline-dir "$OLD" --output build/v8/report
python3 -B Tests/Regression/correction_holdout.py --prepare
python3 -B Tests/Regression/correction_omissions.py --baseline-dir "$OLD" --natural
python3 -B Tests/Regression/v7_extra.py --baseline-dir "$OLD" --output build/v8/v7-history
python3 -B Tests/Regression/v5.py --baseline-tool "$OLD/keyboard-tool" \
  --baseline-index "$OLD/pinyin.kbd" --baseline-model "$OLD/contexts.kbl" \
  --tool .build/release/keyboard-tool --index build/pinyin.kbd \
  --model build/contexts.kbl --output build/v8/history
for task in correction correction_holdout correction_aliases sentences continuation_stems; do
  python3 -B "Tests/Regression/$task.py" --baseline-dir "$OLD"
done
python3 -B Tests/Regression/spoken.py --previous-index "$OLD/pinyin.kbd"
python3 -B Tests/Regression/engine_timing.py --baseline-dir "$OLD"
git show v0.10.1:Sources/KeyboardPinyin/LearningStore.swift >build/v8/old-store.swift
for store in build/v8/old-store.swift Sources/KeyboardPinyin/LearningStore.swift; do
  for test in learning_adaptation learning_reversals; do
    xcrun swiftc -O -swift-version 6 -parse-as-library "$store" \
      "Tests/Regression/$test.swift" -o build/v8/replay
    build/v8/replay
  done
done
```

如已有 [原始训练流](../THIRD_PARTY_NOTICES.md#跨词关联数据)生成的 `build/association/follow.bin`，可以仅重做离线排序。首次构建计数时去掉 `--reuse`，使用原始计数对应的词表和语料。

```sh
python3 -B Tools/Language/continuations.py --reuse
shasum -a 256 Data/Language/next.kbw
# 1bdb6ed11c938c305f7a2babb3c9cf3f026576be37b4678d00aa30dab21e7390
```
