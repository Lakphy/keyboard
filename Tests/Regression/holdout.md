# 第二轮外部续词盲测

本轮固定语料、选样、词界、简拼、回放顺序和统计口径后才允许调用输入法。主指标是**末尾多字完整词的 Top1、Top5、Top9**，同时报告全部左文和训练流中未见末四字的左文。回放以本场首次提交的词为重点，保留全样本结果。首次评测后如据此调参，再测同一批数据应明确标为复测。

## 独立来源与用途

- [Zhou 等，KdConv，ACL 2020](https://aclanthology.org/2020.acl-main.635/) 的[官方固定版本](https://github.com/thu-coai/KdConv/tree/653db76432de09a004ba708a68f8bbd5500e6bec)提供电影、音乐、旅行三领域真人知识对话，各取 test 150 场。只读对话正文，不使用知识库、实体或关系标注。数据无稳定逐轮用户标识，只用于静态评测。仓库采用 Apache-2.0。
- [Quan 等，RiSAWOZ，EMNLP 2020](https://aclanthology.org/2020.emnlp-main.67/) 的[官方固定版本](https://github.com/terryqj0107/RiSAWOZ/tree/1e2d3be2b25a0540519db1664a172d85ddd62b29)提供真人扮演用户与服务方的任务对话。取官方 `all_test600_new.json` 的 600 场，仅使用用户侧消息和对应分词。按原轮次回放同一场内的用户侧，不混入服务回复。许可为 CC BY-NC 4.0，限本地非商业研究。
- [UD Chinese-CFL](https://universaldependencies.org/treebanks/zh_cfl/index.html) 的[固定版本](https://github.com/UniversalDependencies/UD_Chinese-CFL/tree/9cb1724ff3f633efe8e5b59d8f577841cc12577d)提供外语学习者简体中文作文及人工词界，取 test 原文作为书面语对照。许可为 CC BY-SA 4.0。保留原始表达，写作偏误可能影响命中率。

评测语料、分词工具与注音工具均不随输入法发布，不参与模型和词库构建。KdConv 按 [THULAC 0.2.2](https://pypi.org/project/thulac/0.2.2/) 的纯分词模式切分。其余两组采用来源提供的词界。每字首字母取自 [pypinyin 0.55.0](https://pypi.org/project/pypinyin/0.55.0/) 的 `Style.FIRST_LETTER`。词界和自动注音可能有误，分词器可见完整文本。续词引擎只能看到左文，简拼引擎另有模拟按键。

## 样本固定与排重

1. 取连续 6–64 字汉字段，字符范围 U+4E00 至 U+9FFF。KdConv 按单条消息抽取，另两组在非纯汉字词和句末断开。长段整段舍弃。按 film、music、travel、RiSAWOZ、CFL 原始顺序全局去重。
2. 去掉与前一轮三个来源完整汉字段相同的 80 条。仅冻结命中的零起始位置编号，重建方法写在 [holdout_data.py](holdout_data.py) 的 `PRIOR` 旁。前一轮来源仅用于排重。
3. 按 [corpus.py](../../Tools/Language/corpus.py) 的 SHA-256 校验 LCCC-base train 及 Common Voice 三个文本。沿用训练侧去 ASCII 空格、非汉字断开的计数规则。另读固定的 `build/v4/input/zh.txt` 归一化补充训练流，每行一个连续汉字段。如果一个评测片段完整等于任一训练片段，移除该片段的所有任务。
4. `unseen4` 额外要求**目标之前的最后四字**在全部训练片段的任意位置从未连续出现。先于频数剪枝检查。该条件不排除更短搭配、词库收词、改写、共享事实或本场此前已经学习过的词。因此不能用它证明目标词本身未见。
5. 对通过长度筛选和全局去重后仍有片段的 599 场 RiSAWOZ 原始编号使用种子 `keyboard-holdout-1` 和 SHA-256 排序，前 300 场独立用于时序回放。同一场不跨静态和回放任务。公开数据不提供足以跨场合并的稳定用户标识。

| 来源 | 原始片段 | 通过长度 | 去重后 | 前轮重合 | 训练重合 | 静态片段 | 回放片段 | 不可注音 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| kdconv | 28319 | 12987 | 11141 | 32 | 576 | 10533 | 0 | 0 |
| risawoz | 10747 | 5854 | 5081 | 48 | 162 | 2448 | 2423 | 0 |
| cfl | 918 | 757 | 757 | 0 | 20 | 737 | 0 | 0 |
| 合计 | 39984 | 19598 | 16979 | 80 | 758 | 13718 | 2423 | 0 |

## 任务

静态所有目标词之前至少保留 4 字。所有续词任务均不按输入法词表过滤。自然末词和句中词可能是语气词、人名、地名及低频词。相同观察位置及目标复用于多个切片时只算一个基础事件，各表不可相加。

- `tail-multi` 从分词结果直接取末词，长度至少两字，无上限。`tail-word` 保留单字。`tail-raw2` 不看词界，机械取末两字作对照。
- `mid-word` 在右侧还至少有两字的完整词中，按固定哈希每片段选一个。`mid-two` 独立从符合条件的两字词中选一个。
- 每字简拼在每段的完整词中，对 2、3、4 字三种长度各自最多抽一个。用真实观察词的逐字拼音首字母拼接，非逐字可注音的小写 ASCII 结果不计入，数量单列。每个输入码以相同目标分别测试提供上文和不提供上文，按同一观察位置配对。完整简拼的结果不可当作零按键续词准确率。

共 37,779 项静态续词、13,547 个简拼位置、8,825 次时序提交。

| 任务 | 全部 | 未见末四字 |
|---|---:|---:|
| 静态 `tail-word` | 13547 | 3016 |
| 静态 `tail-multi` | 5886 | 1441 |
| 静态 `tail-raw2` | 13718 | 4241 |
| 静态 `mid-word` | 10681 | 2412 |
| 静态 `mid-two` | 7361 | 1748 |
| 简拼 `all` | 13547 | 3265 |
| 简拼 `len2` | 10781 | 2702 |
| 简拼 `len3` | 2250 | 468 |
| 简拼 `len4` | 516 | 95 |
| 回放 `all` | 8825 | 2085 |
| 回放 `first20` | 5303 | 1248 |
| 回放 `new-target` | 6744 | 1636 |
| 回放 `multi` | 4766 | 1186 |
| 回放 `new-target-multi` | 4137 | 1044 |
| 回放 `seen-other` | 1753 | 366 |
| 回放 `seen-pair2` | 328 | 83 |
| 回放 `later` | 3522 | 837 |
| 回放 `seen-pair4` | 122 | 22 |

时序回放只使用同场既往提交。符合条件的词按原文顺序各提交一次。每段最前面不足四字左文的词既不评分也不提交。场次切换时重置所有学习状态，保留原有轮次。工具 `replay-next` 接收场次、左文和实际提交词三个字段，必须先返回预测再学习本次提交。评测器依据先前提交独立标注时间关系，无法单凭汇总表验证引擎内部状态切换。严格切片保持原有学习历史，只在计分时筛选。

- `all` 是无条件全样本。`new-target` 是本场此前未提交过的目标，`seen-other` 是已提交过但左文末两字与此前不同，`seen-pair2` 是该词与同一末两字组合已经提交过。这三组互斥。`seen-pair4` 要求末四字也相同。
- `multi` 和 `new-target-multi` 分别表示多字词和首次多字词。`first20` 与 `later` 是每场前 20 次及其余提交。`changed` 是前九候选文字或顺序有变化的事后诊断样本。对话级回放不代表真实键盘上的跨日使用、手动选词或纠错行为。

`ambiguous` 是首次运行前另设的简拼诊断分组。整批简拼中，同一组字母对应至少两个不同真实目标词的位置才纳入该分组。仅供评分分层，不参与选择题目、构建请求、排序或过滤。主测全样本保持不变。

## 读表方式

| stage | 表中 old | 表中 new |
|---|---|---|
| static | 旧版零按键 | 新版零按键 |
| personal | 旧版回放 | 新版回放 |
| learning | 新版静态 | 新版回放 |
| initial-context | 旧版有上文简拼 | 新版有上文简拼 |
| initial-plain | 旧版无上文简拼 | 新版无上文简拼 |
| context-effect | 新版无上文简拼 | 新版有上文简拼 |
| old-context-effect | 旧版无上文简拼 | 旧版有上文简拼 |

`summary.tsv` 报各来源和合并样本的分母、命中数、MRR@9、命中增减次数、排名提高或降低次数及命中率变化百分点。按前九位置原序精确匹配，仅接受实际出现的词，其他合理续写计为失误。未命中在排名比较中排为第十，倒数排名取零。静态同左文或相同简拼的相同请求只查一次，出现位置各自计分。按位置加权，语料较多的领域对合并指标的贡献更大。

合并行按来源分层，以完整对话或 CFL 原句为聚类单位，做 2,000 次配对 bootstrap。Top1、Top5、Top9 的变化量区间按第 2.5 和 97.5 百分位计算，单位为百分点。单来源行、聚类数不足两组时区间留空。聚类无法涵盖未公开的跨场用户或跨句同文档依赖。多分组探索未校正多重检验。

## 复现

仓库根目录使用 Python 3.9 或以上版本。按 [上轮说明](blind.md) 备好四份原始训练文件，按本轮构建步骤生成补充训练流。下载前确认数据用途符合来源许可。仅 `--fetch` 会联网取得缺少的公开资源，不发送任何输入。脚本仅在 `build/holdout` 写入原始下载、排重标记、词长和汇总。复用已有 THULAC 时会从本地复制已固定的工具文件。不要将缓存或原文加入仓库。

```sh
python3 -m pip install pyarrow==20.0.0
python3 -B Tools/Language/articles.py --fetch
python3 -B Tests/Regression/holdout.py --fetch --prepare
python3 -B Tests/Regression/holdout.py \
  --tool .build/release/keyboard-tool --index "$NEW_INDEX" --model "$NEW_MODEL" \
  --baseline-tool "$OLD_TOOL" --baseline-index "$OLD_INDEX" --baseline-model "$OLD_MODEL" \
  --output build/holdout/report
```

`--prepare` 只校验并重建任务，不调用引擎。本轮两版均需支持 `associate` 和 `replay-next`。评测前后比对工具、模型和索引指纹，写入 `hashes.tsv`。无逐句候选输出。完整下载地址及哈希以 [holdout_data.py](holdout_data.py) 为准。

| 输入 | SHA-256 |
|---|---|
| film.json | `5ba2b79f9791bedbe5fe8a1bf5d7cbf277697743ee426ecd05459d9e28bcf21b` |
| music.json | `46f048c5db9dde45127cf6630b2fa06b685be369b71c5bc2dc3022d3f4bbad65` |
| travel.json | `730426b0997b8375c8477c7e658c0ec645fced6ab8d546adda114b21cf30faac` |
| risawoz.json | `39aad40f53576c9ce0e100349b744f764ce0804544d085009a308e26326fcb4f` |
| cfl.conllu | `5eb666265585bc1cd1a04ea5ca2d94f2ddc6f00b782ae7dfe815e08504879923` |
| pypinyin.whl | `d53b1e8ad2cdb815fb2cb604ed3123372f5a28c6f447571244aca36fc62a286f` |
| thulac.whl | `642503118cb08afdd3ed0b0e5d0a8d1305185b7b2fd7fececee27b204a586320` |
| 原始四份训练流重合标记 | `2507ec9a20c421772d340931b6c2cf9f0e3b4a9125486d5ef9d276f1fcc7f592` |
| 附加训练流 zh.txt | `f1e667b167fca92370ffde7d3c2a03830b32413bba1ebcec20d7ad5cf718b7f0` |
| 附加训练流重合标记 | `2b1668c8ef4721a7964f0903f7972c1b3f2a3c2027fe62e783ed8d067242f02b` |
| 词界缓存 | `be01babb07c38cb934ba430c532a2701c86f6d581a62025fa4d19c3d391914e3` |
| 全部有序任务 | `8cb616692a10ec40905acbc9e5bc334e63c3913fdf142d01a2d80632e9bfea0c` |
