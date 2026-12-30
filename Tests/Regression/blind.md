# 独立来源续词盲测 v1

本协议在运行输入法前固定数据、抽样、评分和报告口径。评测数据仅在本地使用，不进入键盘词表、语言模型、调参集或发行包。运行后只输出汇总。若依据结果调整模型，后续同批分数应标作复测。

## 外部数据

- [Li, L. 的 The spoken L1 corpus](https://github.com/blculyn/The-spoken-L1-corpus/tree/7eaf1b14a0fd5cfdfaa7d4bca760906614891d33) 收录 22 位汉语母语者的 26 场非正式交流。仅读取 `Transcripts of L1 speech` 中受访者的独立转写，按原文件行序处理。依 [CC BY-NC 4.0](https://github.com/blculyn/The-spoken-L1-corpus/blob/7eaf1b14a0fd5cfdfaa7d4bca760906614891d33/License) 用于本地非商业研究。引用 Li, L. (2021). *A spoken Chinese corpus: Development, description, and application in L2 studies* [Unpublished Doctoral dissertation]. Massey University.
- [Zhu 等人的 CrossWOZ](https://github.com/thu-coai/CrossWOZ/tree/df82c9fdff91b9b130f2d6b89110d3870ba6260e) 取官方 test 的 500 场人与人任务式文字对话，仅使用用户侧，按对话内消息顺序回放。[论文](https://aclanthology.org/2020.tacl-1.19/)和[仓库许可](https://github.com/thu-coai/CrossWOZ/blob/df82c9fdff91b9b130f2d6b89110d3870ba6260e/LICENSE)可供核对。
- [UD Chinese GSDSimp](https://universaldependencies.org/treebanks/zh_gsdsimp/index.html) 使用[固定版本](https://github.com/UniversalDependencies/UD_Chinese-GSDSimp/tree/b79a1c2f7ba7f9b264808d91c6886a67b7f847a3)的简体中文 test 和原有词界，依 CC BY-SA 4.0。百科书面语仅作静态跨领域对照，与 Common Voice 中的百科来源可能有共同上游。分别报告三组，不把书面语当作聊天记录。
- 前两种对话的转写缺少人工词界，用 [THULAC 0.2.2](https://pypi.org/project/thulac/0.2.2/) 的 `seg_only=True` 离线分词。分词器可以看到完整片段，输入法仅收到目标之前的左文。分词误差、口语停顿和任务设定会影响结果。词长不限，只有下文标明的单独对照使用旧词表。

## 固定样本

按上述来源顺序取连续 U+4E00–U+9FFF 汉字段，保留 6–64 字，不截断长段。转写在行、非汉字处断开，文字对话按每条消息分别断开，树库在句界和非纯汉字词处断开。完整片段跨来源、跨场次全局去重，保留首次出现。原始资料仅供本地读取，缓存只保存重合标记和词长。

扫描 [corpus.py](../../Tools/Language/corpus.py) 校验过的四份原始训练输入，含 LCCC-base train 和 Common Voice 的 cn、sentence-collector、wiki.zh-cn。按训练计数器跳过 ASCII 空格，以其余非汉字断开。若完整片段与任一训练片段完全相同，删除整段以及它的所有任务。`unseen4` 进一步要求**目标之前的最后四个字**从未作为连续窗口出现在任何训练片段的任何位置，包括后续被模型剪掉的窗口。这里没有检查更短的共用片段、词典收词、同义改写或训练流之外的来源。

| 来源 | 原始片段 | 通过长度 | 全局去重后 | 排除训练重合 | 静态片段 | 回放片段 |
|---|---:|---:|---:|---:|---:|---:|
| spoken | 6456 | 4802 | 4802 | 25 | 2810 | 1967 |
| crosswoz | 13450 | 7173 | 5583 | 116 | 3963 | 1504 |
| gsd | 1889 | 1095 | 1083 | 4 | 1079 | 0 |
| 合计 | 21795 | 13070 | 11468 | 145 | 7852 | 3471 |

按来源、受访者编号或 CrossWOZ 用户方标注员编号进行固定 SHA-256 排序，取前 9 位口语受访者和前 20 位文字对话用户作回放，其余只作静态评测。哈希种子为 `keyboard-blind-v1`。同一参与者不会横跨两项任务。采样和词界已固定，见 [blind_data.py](blind_data.py)。

## 静态评测

提供完整左文，至少 4 个汉字。按相同左文去重查询，两版本都用 `associate`，发送左文、制表符、短横线。按每个原始观察位置计分，目标仅接受原文精确匹配。相同位置和目标只生成一条事件，允许属于多个分表。总计 23,738 项，以下分母不可相加。

| 任务 | 定义 | 全部 | unseen4 |
|---|---|---:|---:|
| tail-word | 末尾完整分词，含单字 | 7816 | 2969 |
| tail-multi | 末尾完整分词，至少两字 | 3207 | 1404 |
| tail-raw2 | 末两字，不检查词界 | 7852 | 3552 |
| tail-legacy2 | 末两字在固定旧版拼音表中，仅沿用旧版收词条件 | 4442 | 1913 |
| mid-word | 在右侧至少还有两字的完整词中，固定哈希选一个 | 6850 | 2400 |
| mid-two | 同上，限长度两字的完整词 | 5606 | 2018 |

## 个人时序评测

回放 29 位参与者的 144 个独立场次。每场从空学习状态开始，同一场内按原文先后回放所有符合条件的完整分词，每个位置只提交一次。场次间不拼接，跨场先后不作假设。口语转写和任务式对话可代理同一说话者在一段时间内的复用，无法直接代表真实输入法长期留存、跨应用迁移或纠错习惯。

对照为新版 `associate` 的静态候选，实验为同一新版的 `replay-next`。每行发送场次编号、左文、真实提交词，字段用制表符分开。工具须先取得预测再学习本次真实提交，场次切换时清空所有学习。每个片段开始的不足四字左文位置不参与学习。严格切片仅改变统计范围，保留该场之前所有合格提交。

- `all` 无条件保留全部 33,343 次观察，其中 11,448 次严格未见。另报 `multi` 多字词，`first20` 每场前 20 次，`later` 其余提交。
- `new-target` 本场此前未提交过该词，`seen-other` 提交过但此前左文末两字不同，`seen-pair2` 同一左文末两字与目标词的组合已出现。三项互斥，分别有 10,638、19,268、3,437 次。`seen-pair4` 进一步要求末四字相同，共 534 次。
- `changed` 仅在静态与回放的前九候选文字或顺序实际不同时计入。这是事后诊断分组，不能替代所有观察上的效果。

## 指标和解释

`summary.tsv` 分来源、任务及左文条件列出分母、Top1/5/9 命中数和 MRR@9。未命中倒数排名记零。候选按原有顺序保留重复项。其他合理续写仍会记为失误。各样本按位置等权，发言较多的用户权重更大。

`gain1/loss1` 与 `gain9/loss9` 是两版本间由未命中变命中及相反变化的次数。`improved/regressed` 统计目标排名升降，前九未命中统一视作第十名。`delta1_pp/delta9_pp` 表示命中率变化的百分点数。`low/high` 为按来源分层的配对聚类 bootstrap 95% 百分位区间，固定种子重复 2,000 次。口语及文字对话按参与者整体重抽，保留每个参与者所有场次，树库按原句聚类，无法覆盖同文档跨句相关性。聚类数不足两个时不报告区间。小分组和多项探索性对照应谨慎解读。

## 复现

在仓库根目录使用 Python 3.9 或以上版本。训练原始文件默认位于 `build/association/source`，只有获取资源时需要联网。首次重建会在 `build/blind` 临时解压已验证的分词工具，不安装系统软件。仅在同意各来源许可的情况下下载。

```sh
mkdir -p build/association/baseline build/association/source
git show 74b7403f10e72a39c9d104e594ee81afadbc9ad2:Data/pinyin.tsv > build/association/baseline/pinyin.tsv
python3 -B - <<'PY'
from Tools.Language.corpus import SOURCES, WORK, fetch
for name in SOURCES:
    fetch(WORK / "source", name)
PY
python3 -B Tests/Regression/blind.py --fetch --prepare
```

仅校验和重建样本可以去掉 `--fetch`。执行评测时将环境变量指向待比较的索引和模型文件。需要两套支持 `associate` 的工具，新版还要支持 `replay-next`。

```sh
python3 -B Tests/Regression/blind.py \
  --tool .build/release/keyboard-tool --index "$NEW_INDEX" --model "$NEW_MODEL" \
  --baseline-tool "$OLD_TOOL" --baseline-index "$OLD_INDEX" --baseline-model "$OLD_MODEL" \
  --output build/blind/report
```

### 冻结摘要

| 输入或任务 | SHA-256 |
|---|---|
| spoken.zip | `69040c9bd3ad11d370b38b403e8e039c38b71ba57ae49941cb5e35080282c804` |
| crosswoz.zip | `e57703894995211bba8638f130dc7df81e8992b71f3c05c10022ad23d6ca5310` |
| gsdsimp.conllu | `5af5c5b74afb334f2d4f6e95e32764a22569c809726edaa2be59761616452f0b` |
| thulac.whl | `642503118cb08afdd3ed0b0e5d0a8d1305185b7b2fd7fececee27b204a586320` |
| 旧口径词表 | `4692dc734c699a2e59fea08001836aab7273ab74c005b1d2d800007541b69e33` |
| 训练重合标记 | `9ded1fe294c621ba72316ee15114668822d92f7c8ee1e5e0defe9da0510bd4de` |
| 词界 | `e83d84248a4f9ce8dd9a3fef7abce33dcaad5db4ae93af2048dbcc0498bec209` |
| 全部有序任务 | `421d5c5a9aaf260dc04c5ae69f534f42dcb4320b86a8be26e6ff6ea096039371` |
