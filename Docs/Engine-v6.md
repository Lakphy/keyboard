# keyboard 引擎第六轮升级

这次提升最大的是**连续打拼音，最后几个字只打首字母**。在 11,547 个片段里，整句首选命中从 2,421 次提高到 3,183 次，净增 762 次。长词补全也有明显提升。已经上屏后，仅凭上文猜下一个词，首选命中数持平。

[输入示例](Usage.md#用首字母选词) · [分来源命中与回退](Benchmarks/engine-v6.tsv) · [上轮语料协议](../Tests/Regression/v5.md) · [数据来源与许可](../THIRD_PARTY_NOTICES.md)

| 在同一输入框里操作 | 默认首选 | 选择依据 |
|---|---|---|
| 输入 `shurufack` | 输入法词库 | 已解出的「输入法」帮助区分「词库」「参考」「查看」 |
| 输入 `xiangqush` | 想去上海 | `sh` 可以是两个首字母。继续输入韵母会重新按音节解码 |
| 输入 `zhuomianbj` | 桌面背景 | 同一句里的「桌面」参与 `bj` 排序 |
| 输入 `woxqbj` | 我想去北京 | 保留多种词边界，允许「想去」和「北京」分开参与排序 |
| 输入 `daziji` | 打字机 | 已收录的完整读音获得额外权重 |
| 已上屏「全国人民代」 | 表大会 | 只插入缺少的词尾 |

默认首选在 macOS 的 NSTextView 中用空白学习记录验证。空格确认候选，回车保留拼写，数字可改选。用户词库、当前上下文及学习记录都可能改变顺序。

## 从 Rime 源码学到了什么

Rime 的核心 [librime](https://github.com/rime/librime/tree/5365634b5c127be7eff693669de5c6973df2e575) 采用 [BSD 三条款许可](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/LICENSE)。此次阅读固定在 `5365634`。拼音方案、语法模型、上屏后预测插件和 macOS 前端是不同项目。用户实际看到的效果也取决于启用的方案和数据。

| 环节 | 阅读源码后的判断 | keyboard 的处理 |
|---|---|---|
| 引擎组织 | [Engine](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/engine.cc) 将按键处理、分段、翻译与过滤分开，便于替换局部算法 | 保留 Swift 的 ConversionEngine 接口和 InputSession，把整句搜索从 PinyinEngine 拆到独立的 SentenceDecoder。解码状态限于一次转换 |
| 拼写 | [Prism](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/dict/prism.cc) 查找可匹配的前缀，[Syllabifier](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/algo/syllabifier.cc) 在图中保留不同拼写和纠错路径，再淘汰无效边 | 沿用现有内存映射索引。离线计算拼写前缀对应的长度，跳过无效查询，仍用原词表做严格匹配 |
| 简拼与纠错 | [朙月拼音](https://github.com/rime/rime-luna-pinyin/blob/master/luna_pinyin.schema.yaml) 用拼写规则表示简拼和声母。[Corrector](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/dict/corrector.cc) 提供容错检索 | 拼写歧义交给上下文消解。保留原有的[输入纠错](Correction.md)、明确分隔符和删除后的行为，避免新增全局替换 |
| 词和句的竞争 | [ScriptTranslator](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/gear/script_translator.cc#L464-L518) 先查用户词和系统词，有可靠的非纠错整词时会跳过造句 | 保留手动词条优先的规则，给可靠整词有限加权。这样整句仍有机会胜过低频同码词 |
| 语境打分 | [Poet](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/gear/poet.cc) 在词图中找低成本路径，[Grammar](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/gear/grammar.h) 可为候选词提供条件分数，[Octagram](https://github.com/lotem/librime-octagram/tree/57d18b9f58e5284bd891d559f6bdd16cf60341e9) 是可选模块 | 在原有束搜索和字级统计上加入词级关联。只为拼写实际命中的候选计算向量相似度，末词还可以使用未上屏的左文 |
| 个人词典 | [Memory](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/gear/memory.cc)、[UserDictionary](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/dict/user_dictionary.cc) 和 [Dynamics](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/algo/dynamics.h) 将使用次数和逻辑时间用于动态排序 | 同一拼写保留多次选择的证据。只按主动确认更新权重，使用 keyboard 自己的衰减公式和存储格式 |
| 词表生产 | [词条收集](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/dict/entry_collector.cc)和[短语编码](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/algo/encoder.cc)区分显式读音与推导读音。[雾凇拼音](https://github.com/iDvel/rime-ice/blob/main/rime_ice.dict.yaml)分层组织词表 | 基础词、原会话词和新增口语词分开维护。构建时检查重码、异读和新旧词权重 |
| 上屏后预测 | 独立插件 [librime-predict](https://github.com/rime/librime-predict/blob/920bd41ebf6f9bf6855d14fbe80212e54e749791/src/predictor.cc) 会检查提交历史和操作类型。[数据生成器](https://github.com/rime/librime-predict/blob/920bd41ebf6f9bf6855d14fbe80212e54e749791/tools/make_predict_data/src/main.rs) 建立前后缀关系 | 离线构建词尾记录，优先查最长的上文，强证据才提升到第一位。保留现有的续词开关和个人联想排序 |
| macOS 前端 | [鼠须管控制器](https://github.com/rime/squirrel/blob/master/sources/SquirrelInputController.swift) 在预编辑、光标和选区未变时减少重复写入 | [InputSession](../Sources/keyboard/InputSession.swift) 已有预编辑去重。保留当前按键、菜单、候选窗和动画行为 |

这一版继续用 Swift 离线运行，未引入 Rime 运行库、脚本执行器、外部语法模型或大语言模型。词库原有的[袖珍简化字拼音](https://github.com/rime/rime-pinyin-simp/blob/615f87326eb3a03bc529c1e0c63b2f6bd30fa456/pinyin_simp.dict.yaml)来源不变。本轮新增词全部来自项目已有的训练统计，没有导入其他方案的代码或整套词库。

## 实现细节

### 在用户确认前利用前文

1. [SpellingPrefixes](../Sources/KeyboardPinyin/SpellingPrefixes.swift) 在 KBD3 索引末尾追加 26³ 个 64 位长度位图和一个签名，共 140,616 字节。前三个字母查到的位图与个人词表的长度集合取并集。短编码仍可查，旧索引缺少这段数据时走原有路径。
2. [PinyinEngine](../Sources/KeyboardPinyin/PinyinEngine.swift) 从后向前估算各位置的可达路径。贯穿整个编码、至少三个音节、词频权重达到 50 的精确整词，成本降低 2.5。这个条件用于防止常见单字把有根据的整词拆散。
3. [SentenceDecoder](../Sources/KeyboardPinyin/SentenceDecoder.swift) 从前向后搜索。每个位置最多展开三个词边界，输入在 24 字节以内时保留八条路径，更长时保留五条。相同文本只留成本最低的路径。分数包括词频、拼写类型、字符转移、词组搭配和词级语义。
4. [InitialsIndex](../Sources/KeyboardPinyin/InitialsIndex.swift) 复用项目的 96 维本地向量。只给已匹配的 2–4 字词做点积。其他路径须与领先路径共享紧邻的两个字，才可复用这部分分数。
5. 若末词由 2–4 个辅音首字母组成，[简拼排序](../Sources/KeyboardPinyin/InitialsRanking.swift) 合并已确认的左文与句内前缀，结合原路径领先幅度重新排词。遇到 `sh`、`ch`、`zh` 这类可能仍在输入的声母，需要额外语境支持。换首选后原路径保留在第二位。明确分隔、删除回退等场景跳过这次末词扩展。前缀不会被提前提交或记入学习记录。

### 词库与续词

[口语词表生成器](../Tools/Language/conversation.py) 从既有训练统计中筛选片段，以整词读音优先，限制多音字的派生读音，再按全拼、首字母和混拼检查冲突。[新增词表](../Data/Language/spoken.tsv) 收录 478 个短语、479 条读音，包含「我睡觉」「休息好」「睡觉啦」等。总记录数从 328,449 增至 328,928。五份统计模型的内容保持不变。

[ContinuationCompiler](../Sources/KeyboardPinyin/ContinuationLexicon.swift) 对同一词的不同读音只取最大权重。编译时生成 3–10 字词头和至多 6 字的剩余部分。运行时优先查最长词头。首位补全要求词头至少四字、整词权重至少 15、整词权重不低于词头独立使用权重的一半，且领先第二补全至少一倍或只有一个补全。证据不足时放到后排，最后再应用个人续词偏好。

### 个人选词与隐私

[LearningStore](../Sources/KeyboardPinyin/LearningStore.swift) 最多保存 2,048 个拼写，每个保留四个确认词。每次主动确认给该词加 1，最高 4，同码其他词额外乘以 0.75。每经过 512 次确认，历史贡献减半。低于 1/16 的记录退出排序。逻辑时间由选择推进，几天不打字不会导致偏好过期。

学习仍默认关闭。开启后拼写与选词以明文保存在本机，可在设置中清除。[数据说明](Usage.md#用户词库)列出了保存位置。旧格式可以直接读取，写入按批次在后台执行。关闭时保存待写入的选择并释放内存，清除后排队中的写入不会恢复旧记录。诊断中的模型编号更新为 6，便于区分不同算法的统计。

单独模拟 1,000 次同码选择，每十次偶尔换一个词，下一次首选命中由旧规则「总记上一次」的 799 次提高到 899 次。每 50 次彻底换一次习惯，命中由 980 次降至 942 次。持久偏好较难被一次误选覆盖，代价是改用新词时可能需要连续确认三次。该模拟不含用户数据，只检查个人排序规则。

## 评测结果

### 连续拼写

基线是 keyboard v0.9.4（`91d8b38`）。双方各用自己的 Release 程序、索引及配套模型，使用空学习记录，开启纠错。该对比没有运行 Rime 或 Apple 拼音。语料沿用上一轮的 SmoothConv、C³、TNEWS 和 IFLYTEK，属于回归评测，不能当作新一轮独立盲测或个人打字准确率。

[整句测试脚本](../Tests/Regression/sentences.py) 从 14,246 个位置各取目标前四字与 2–4 字目标，按完整片段去重。片段 SHA-256 首字节小于 48 的用于开发，其他可编码片段用于测试。读音由固定版本的拼音工具生成，可能包含多音字误标。每个片段生成三种拼写，整串一次送入引擎，不提供词边界或额外上文。只有一次确认可上屏整串目标才算命中，部分上屏候选照占名次。测试共 34,641 次，任务摘要为 `4ae1d1f5afb21fb81d3b4bf5d07e59f902afcf2e7c18872dcbddc6bbc97ea112`。

| 每组 11,547 个片段 | 首选命中率 | 前五命中率 | 新增首选 | 失去首选 | 净增首选 |
|---|---:|---:|---:|---:|---:|
| 前四字全拼，末词首字母 | 20.97% → 27.57% | 37.96% → 42.83% | 972 | 210 | +762 |
| 全拼 | 50.36% → 52.07% | 73.59% → 74.22% | 320 | 123 | +197 |
| 全拼和首字母逐字交替 | 16.83% → 17.80% | 28.15% → 28.60% | 282 | 170 | +112 |

末词简拼在四个来源的首选均提高。交替输入在 C³ 的首选从 785 次降到 777 次，SmoothConv 的前五从 831 次降到 825 次。按来源的统计见[汇总数据](Benchmarks/engine-v6.tsv)，其中 full、tail、alternate 分别表示全拼、末词首字母和交替输入。

### 已上屏的上文能帮多少忙

| 任务 | 样本数 | 首选命中次数 | 前五命中次数 |
|---|---:|---:|---:|
| 给定已确认上文，单独输入目标词的首字母 | 14,246 | 7,312 → 7,313 | 10,223 → 10,224 |
| 无上文，单独输入目标词的首字母 | 14,246 | 3,621 → 3,621 | 7,472 → 7,472 |
| 只凭上文猜自然语料的末词 | 15,030 | 1,951 → 1,951 | 3,925 → 3,927 |
| 按时间回放的个人续词 | 19,941 | 2,331 → 2,331 | 5,493 → 5,497 |
| 给定词典长词的开头，补全余下部分 | 4,297 | 2,729 → 3,789 | 3,580 → 4,091 |

前四行复用 [v5 评测](../Tests/Regression/v5.py)。最后一行是[词典补全测试](../Tests/Regression/continuation_stems.py)，只从旧词表抽取 5–12 字、权重至少 20 的词，每个前缀计一次，接受对应的任一合格词尾。这个定向任务的首选从 63.51% 升至 88.18%。真实语料里，下一词可能与已上屏的内容构成全新搭配，这一项仍只有 12.98% 的首选命中率。

### 新词挤掉了哪些旧词

[口语扩词对照](../Tests/Regression/spoken.py) 固定新版程序和五份模型，仅改变是否加入新词表。下表评估词表能否被搜到，新增词条本身参与了选样，不能据此推算用户日常输入的命中率。

| 受影响的编码与词 | 组合数 | 首选命中次数 | 前五命中次数 |
|---|---:|---:|---:|
| 新短语的全拼 | 479 | 471 → 477 | 476 → 479 |
| 新短语的首字母 | 478 | 26 → 63 | 28 → 393 |
| 新短语的混拼 | 3,579 | 2,112 → 2,869 | 2,559 → 3,473 |
| 原来可见的旧词 | 3,678 | 920 → 920 | 2,572 → 2,337 |
| 其中权重至少 30 的旧词 | 1,961 | 821 → 821 | 1,728 → 1,728 |

原有的 920 组词典首选都保住了。235 组低权重旧词退出前五，按编码与词的组合计数，同一个词可以对应多个编码。原词仍在词库里。

### 误拼与正常输入

| 同时开启纠错的两版程序 | 数量 | 首选命中次数 | 前五命中次数 |
|---|---:|---:|---:|
| 固定常用词的单次误触 | 8,199 | 5,514 → 5,509 | 7,468 → 7,468 |
| 正常拼写及同码对照 | 808 | 673 → 675 | 755 → 756 |
| 留出的模拟误拼 | 1,000 | 553 → 553 | 862 → 862 |
| 留出的完整词和词组 | 2,000 | 1,918 → 1,918 | 1,998 → 1,998 |

五条首选回退均存在合法混拼的竞争。例如 `wshuijiao` 会优先给出「我睡觉」，误按了 `w` 的用户要找的「睡觉」退到第二。其他四条是 `youyjian` 的「邮件」、`ygongzuo` 的「工作」、`dshanghai` 的「上海」和 `hguangzhou` 的「广州」。目标都仍在前三。以上误触由脚本生成，没有用个人输入记录。

### 性能与验证边界

在同一台 M1 Pro 上交替运行两个 Release 工具。每个模式先各预热一轮，再取九轮分位数的中位数，每轮 4,560 次查询。下表单位为微秒。计时范围是[引擎调用](../Sources/KeyboardTool/main.swift)，不包括应用启动、IMK 传输、候选窗绘制或屏幕刷新。

| 模式 | P50 | P95 | P99 |
|---|---:|---:|---:|
| 常规逐键 | 18 → 16 | 73 → 77 | 109 → 114 |
| 带前文的逐键转换及一次续词查询 | 51 → 51 | 109 → 111 | 150 → 163 |
| 仅查续词 | 8.25 → 8.25 | 12.25 → 12.42 | 19.79 → 19.96 |
| 仅查有个人记录的续词 | 12.08 → 12.08 | 18.46 → 18.67 | 29.42 → 29.33 |

逐键 P50 缩短 2 微秒，P95 增加 4 微秒。带前文的 P99 增加 13 微秒。词典索引从 81,734,273 字节增至 83,514,260 字节，增加约 1.70 MiB。数字反映固定负载，仍会受到机器负载和缓存影响。

`make verify` 通过 282 项 Swift 测试、13 项发行脚本测试和应用自检，包含 48 轮跨帧交互、英文混排、笔画和续词回放。另用隔离的 NSTextView 加载安装后的资源，验证 21 条按键操作和 3 个长词补全。这里使用同一套输入会话代码，没有在其他应用采集或回放个人输入。

## 如何复测

从 v0.9.4 的独立检出目录执行 `make app`。将该版本的 `.build/release/keyboard-tool` 和 `build/` 下的 `pinyin.kbd`、`contexts.kbl`、`next.kbw`、`links.kbt`、`topics.kbs`、`initials.kbr` 放入同一个基线目录。下例使用 `build/baseline-0.9.4`。在新版仓库根目录执行以下命令。

```sh
base=build/baseline-0.9.4
make verify
python3 -B Tests/Regression/spoken.py
python3 -B Tests/Regression/continuation_stems.py --baseline-dir "$base"
python3 -B Tests/Regression/correction.py --baseline-dir "$base"
test -f build/correction-holdout.tsv || python3 -B Tests/Regression/correction_holdout.py --prepare
python3 -B Tests/Regression/correction_holdout.py --baseline-dir "$base"
```

连续拼写和自然续词需要按照[数据与用途说明](../Tests/Regression/v5.md)准备本地评测缓存。首次取回缺少的公开数据时可在 `sentences.py` 命令末尾加 `--fetch`。下一条命令只输出汇总，最后一条要求输出目录为空或尚未创建。

```sh
python3 -B Tests/Regression/sentences.py --baseline-dir "$base"
python3 -B Tests/Regression/v5.py \
  --baseline-tool "$base/keyboard-tool" --baseline-index "$base/pinyin.kbd" \
  --baseline-model "$base/contexts.kbl" --tool .build/release/keyboard-tool \
  --index build/pinyin.kbd --model build/contexts.kbl --output build/v6-replay
```

两版工具分别运行 `bench`、`bench-context`、`bench-next`、`bench-personal`，参数均为各自的 `pinyin.kbd` 路径。核对数字时应同时看整句、单词、续词和延迟，避免只凭某一组长词补全率决定调参。
