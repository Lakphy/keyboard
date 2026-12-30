# 拼音自动纠错

输入 `diama` 后按空格得到「代码」。预编辑仍显示 `dia ma`，直接回车得到 `diama`。想打「嗲吗」可以选第二项，或输入 `dia'ma`。在「keyboard 设置… → 输入」中可以关闭拼音自动纠错。

## 怎么判断一次误按

[词库编译器](../Sources/KeyboardPinyin/IndexBuilder.swift)为常用的 2 到 6 字词建立删除索引。词频至少为 80，拼音长度为 4 到 19 个字母。每次去掉一个字母，保存该字母和原位置。连续相同的字母共用一条记录。每个键最多保留 16 个匹配。

[查询时](../Sources/KeyboardPinyin/SpellingCorrection.swift)，原输入可以直接匹配漏字母的情形。再逐个删掉输入中的字母，按位置核验相邻换序、邻键误按，并通过原词库查找多按和连按。这样每个词只需线性数量的查表操作。单字只额外处理能还原成完整音节的末尾 `gn`。整个过程离线运行，不使用大语言模型。

[候选排序](../Sources/KeyboardPinyin/PinyinEngine.swift)结合编辑类型、词频、与第二名的分差、原拼法能否组成词句、上文带来的概率变化。整词匹配不到时，尝试保留已有的完整前缀或后缀，修正另一侧的一处误按。例如 `woxiangxiediama` 可以得到「我想写代码」。显式分隔音节、用户短语、已有学习首选和退格编辑优先。纠正后的整词使用原输入长度上屏，预编辑区保留原拼写。

算法参考了 [librime 的对称删除和换序检查](https://github.com/rime/librime/blob/master/src/rime/dict/corrector.cc)、[libime 的 QWERTY 邻键配置](https://github.com/fcitx/libime/blob/master/src/libime/pinyin/pinyincorrectionprofile.cpp) 和 [雾凇拼音对误拼与简拼冲突的分析](https://github.com/iDvel/rime-ice/blob/main/rime_ice.schema.yaml)。索引、排序与会话处理均由本项目实现。

## 一次选词能否完整上屏

同一份 Release 引擎、词库与上下文模型，分别关闭和开启纠错，不读个人学习数据。只计算拼音引擎的原始候选。目标文字须完全一致且能消耗全部输入。部分上屏的候选仍占排名位置。前五表示排序前五项，实际浮窗可能因字宽显示更少的候选。

| 留出集 | 数量 | 关闭时首选 | 开启时首选 | 关闭时前五 | 开启时前五 |
|---|---:|---:|---:|---:|---:|
| 相邻字母换序 | 200 | 0% | 75.0% | 0% | 96.5% |
| 漏按 | 200 | 15.5% | 29.0% | 22.0% | 78.5% |
| 重复按键 | 200 | 0% | 70.5% | 5.0% | 82.5% |
| 邻键误按 | 200 | 0% | 47.5% | 0% | 88.0% |
| 多按 | 200 | 0% | 54.5% | 0% | 85.5% |
| **全部误拼** | **1,000** | **3.1%** | **55.3%** | **4.4%** | **86.2%** |
| 正常输入 | 2,000 | 95.9% | 95.9% | 99.9% | 99.9% |

样本在第一次评测前固定。排除开发集中的 80 个目标词及其词库拼音，从内置词表的五个词频区间各抽 200 个 2 到 4 字词。每词随机注入一次错误，保留误按后恰好拼出其他词的样本。正常输入包括这 1,000 个目标的正确拼法，以及另外 1,000 条词表中可拆成两词的短语。开启纠错后这 2,000 条的首选均未变化。留出集仍来自内置词表，误按为模拟生成，结果不能直接推算为真实用户准确率。漏按尤其容易与简拼或未打完的拼音重合。

第一轮按候选文字统计，前五为 87.5%。复核时剔除了 13 条只能部分上屏的命中。随后修正了较弱的建议可能挤走原有前缀候选的问题，未改动抽样或排序权重。用冻结的旧版工具复查，两次留出集的文字命中数一致。

开发集对 80 个常用词生成 8,199 个误拼，首选从 1.02% 提升至 67.25%，前五从 1.24% 提升至 91.08%。另有 808 个正常拼写、简拼、混拼、整句、上下文和冲突词对照，首选均未变化。各类误按样本量不同，结果受多按和邻键错误影响较大。

## 性能与复测

本机旧版和新版交替运行，每轮 4,560 次查询，预热一轮后取 9 轮分位数的中位数。常规逐键 P50 从 16 增至 18 微秒，P95 从 70 增至 79 微秒，P99 从 98 增至 111 微秒。带上文和续词查询的 P95 从 103 增至 110 微秒。仅统计引擎查询。主索引从 63.8 MiB 增至 77.9 MiB。

```sh
make verify
python3 -B Tests/Regression/correction.py --details --output build/correction-dev
python3 -B Tests/Regression/correction_holdout.py --prepare
python3 -B Tests/Regression/correction_holdout.py --output build/correction-results.tsv
.build/release/keyboard-tool bench build/pinyin.kbd
.build/release/keyboard-tool bench-context build/pinyin.kbd
```

[留出集脚本](../Tests/Regression/correction_holdout.py)使用种子 27182818，并校验生成样本的 SHA-256。词库变更可能改变采样池，跨版本对比应保留原来的 `build/correction-holdout.tsv`。如需用旧版二进制比较候选文字，开发集脚本可加 `--baseline-tool`，留出集脚本可加 `--old`，后接旧版工具路径。旧版输出中没有消耗长度，这种对比包含部分上屏的候选。
