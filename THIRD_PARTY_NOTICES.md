# keyboard 第三方数据、模型与软件许可

keyboard 的内置拼音词库、汉字数据及二进制索引由下列开放数据和项目手工补充词表生成。原始数据经过注音规范化、筛选、合并、调整权重与排序。下列许可分别适用于所列数据、模型和软件。

- [Rime 袖珍简化字拼音](https://github.com/rime/rime-pinyin-simp/blob/615f87326eb3a03bc529c1e0c63b2f6bd30fa456/pinyin_simp.dict.yaml)，Apache License 2.0。提供单字、常用词、读音与输入法权重，源自 [Android Open Source Project 的 PinyinIME](https://android.googlesource.com/platform/packages/inputmethods/PinyinIME/)。
- [pinyin-pro-data](https://github.com/chinese-data/pinyin-pro-data/blob/815fe17f80fc7a76aa2b21a842e68229e4b72a4a/data/complete.json)，MIT License。使用其为结巴分词词典添加的读音及随附词频。
- [结巴中文分词](https://github.com/fxsjy/jieba/blob/67fa2e36e72f69d9134b8a1037b83fbb070b9775/jieba/dict.txt)，MIT License。为上项提供词条与原始词频。
- [THUOCL 清华大学开放中文词库](https://github.com/thunlp/THUOCL/tree/a30ce79d895d01ab5132a5c74c29703ff7efb4cc/data)，[MIT License](https://github.com/thunlp/THUOCL/blob/a30ce79d895d01ab5132a5c74c29703ff7efb4cc/LICENSE)。取 IT、财经、成语、医学四表中符合词长和文档频数要求的词。IT 表的频数来自 CSDN 博客，其他三表来自新浪新闻。韩世依、张钰晖、马云山、涂存超、郭志芃、刘知远、孙茂松，《THUOCL：清华大学开放中文词库》，2016。
- [Unicode CLDR 48 简体中文名称](https://github.com/unicode-org/cldr-json/tree/4d06be52b51bb2f75688d0abe55c52a66afed790/cldr-json/cldr-localenames-full/main/zh)，[Unicode License v3](https://github.com/unicode-org/cldr-json/blob/4d06be52b51bb2f75688d0abe55c52a66afed790/LICENSE)。从 `languages.json` 与 `territories.json` 提取语言和地区名。
- [modood 中国行政区划数据](https://github.com/modood/Administrative-divisions-of-China/tree/c49d495b40ac73eb1a66f6eeae5f8fd10696f035/dist)，[WTFPL v2](https://github.com/modood/Administrative-divisions-of-China/blob/c49d495b40ac73eb1a66f6eeae5f8fd10696f035/LICENSE)。从截至 2023 年 6 月的 `cities.json` 与 `areas.json` 提取部分地名，并按隶属关系组合市、区名。拼音词库只收录名称。
- [Unicode 17.0.0 Unihan](https://www.unicode.org/Public/17.0.0/ucd/Unihan.zip)，[Unicode License v3](https://www.unicode.org/license.txt)。以 [UAX #38](https://www.unicode.org/reports/tr38/) 中的 `kRSUnicode`、`kTotalStrokes` 和 `kMandarin` 为依据，取首个部首编号、总笔画和普通话首读音的声调。固定使用 17.0 版本，以保留简体字中「草」九画、「这」七画等常见计数。Unihan 之外的「〇」归入囗部，计一画，读 líng，参照 [CNS 11643](https://www.cns11643.gov.tw/wordView.jsp?ID=82499&SN=&lang=tw) 和[汉典](https://zdic.net/hans/%E3%80%87)。
- [Yi Bai 汉字结构数据](https://github.com/yi-bai/ids/blob/2f5edf58fe49e4a0dcaba73097756c5f0172da07/ids_lv1.txt)，MIT License。采用首个主要表意文字描述序列（IDS），移除附加标记并校验结构。三叠字中的重复部件展开为三个相同部分。

仓库自带生成后的 `Data/pinyin.tsv`，日常构建与输入均不需要下载数据。重新生成时，可用 Python 3.9 或更高版本在项目根目录执行 `python3 Tools/Lexicon/build.py`。该脚本下载指定版本，核对 SHA-256，合并 `Tools/Lexicon/supplement.tsv` 与 `Tools/Lexicon/modern.tsv`，再调用 `Tools/Lexicon/collocations.py` 补充日常搭配，输出 UTF-8 文件。首行为以 `#` 开头的来源及修改说明。其余每行依次为分音节的拼写、候选文本和用于排序的正整数权重，以制表符分隔。

日常搭配按语义和语法分组，覆盖出行、票务、收发快递、点餐、购物、办公、日期和设备操作。每组仅组合列明的前后成分。例如「下周三」可接「上午」或「下午」。读音取自基础词库，个别多音字依上下文指定。与已有词条重合时保留较高的权重。

`Tools/Lexicon/domains.py` 合并上述领域词表、地名和项目编写的 `Tools/Lexicon/contemporary.txt`。只补充基础词库缺少的词，按最长匹配复用已有词组读音，另行标注部分多音字。外部词条与已有全拼重合时，权重不超过原首词的一半。手编现代词在该全拼的原最高权重低于 29 时可提升到 29。

离线重建可执行 `python3 Tools/Lexicon/build.py 源文件目录`。将 `pinyin_simp.dict.yaml`、`complete.json`、`THUOCL_IT.txt`、`THUOCL_caijing.txt`、`THUOCL_chengyu.txt`、`THUOCL_medical.txt`、`languages.json`、`territories.json`、`cities.json` 和 `areas.json` 的上述版本放在同一目录内。在线和离线重建均逐文件校验 SHA-256。

如需重建 `Data/characters.tsv`，请在生成拼音词库后执行 `python3 Tools/Lexicon/characters.py`。该脚本核对固定版本数据的 SHA-256，仅收录词库用字。各列依次为汉字、康熙部首编号、总笔画、首读音声调、IDS、英文逗号分隔的带调拼音。声调 0 表示轻声或未标调。第五列在无可用拆分结构时留空。第六列以 Unihan 的 `kMandarin` 为先，补入 `kTGHZ2013` 和 `kXHC1983` 中的普通话读音，保留顺序并去重。

## 联想统计模型与评测语料

基础联想模型使用 LCCC-base 训练集和 Mozilla Common Voice 的三份简体中文文本统计连续一至四个汉字的出现次数。`Tools/Language/corpus.py` 校验四个输入文件的 SHA-256，调用 `count.cpp` 分段计数并过滤低频片段。`Tools/Language/build.py` 将统计分数与拼音词表、手编搭配合并，生成 `Data/Language/contexts.kbl`。`Tools/Language/conversation.py` 只从同一训练统计中筛选高频口语片段，人工核对后用基础词表注音，生成 `Data/Language/conversation.tsv`。`Tools/Language/continuations.py` 从同样四份训练文本提取一至四字前文后的单字及词表内双字词，利用分词和片段边界统计生成 `Data/Language/next.kbw`。使用同一组已核验的训练流，`Tools/Language/links.cpp` 统计由分词边界标识的词和已收录复合词，以及与近邻词的共现。`linkrank.cpp` 过滤并量化生成 `Data/Language/links.kbt`。独立盲测不生成任何随包词条或模型数据。应用包含量化分数和候选索引，不附带原始语料文件、逐句记录、录音或预训练模型。

### 补充口语词表

`Data/Language/spoken.tsv` 也来自前述 LCCC-base 和 Common Voice 训练统计。每个候选片段至少出现 1,000 次，经过左右边界、相邻片段频次过滤及人工筛选，保留 478 个短语、479 个读音。已有的基础拼音词表和口语词表仍作为统计模型的固定输入。补充词表只在编译应用词库时追加。

在[复现步骤](Docs/Association.md#复现)中生成 `build/association/counts.bin` 后，执行 `python3 -B Tools/Language/conversation.py` 可同时生成两份口语词表。脚本先按词去重并跳过基础词表已收录的词，再按分词数量与词频选择完整注音。只有审核过的通用异读才可派生第二个读音，且该读音须占单字总权重的至少 5%。补充词会检查可能共用的全拼、首字母和混拼编码，限制其权重，减少对原有常用词的影响。

分层和注音设计参考 [librime 的词条收集](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/dict/entry_collector.cc)、[短语编码](https://github.com/rime/librime/blob/5365634b5c127be7eff693669de5c6973df2e575/src/rime/algo/encoder.cc)与[雾凇拼音的词表分层](https://github.com/iDvel/rime-ice/blob/main/rime_ice.dict.yaml)。本次未引入这些工程的代码或额外词表。执行 `make app` 后运行 `python3 -B Tests/Regression/spoken.py` 可对比同一引擎有无补充词表时的覆盖及排名变化。

### 跨词关联数据

`Data/Language/topics.kbs` 由 LCCC-base 训练集与中文维基百科贡献者的条目生成。使用 [Wikimedia 中文维基百科 20231101 导出](https://huggingface.co/datasets/wikimedia/wikipedia/tree/b04c8d1ceb2f5cd4588862100d08de323dccfbaa/20231101.zh)第 0 分片前 100,000 篇。各条目的作者和修改历史可通过导出文件中的原条目链接及[中文维基百科](https://zh.wikipedia.org/)的「查看历史」查询。变更包括简化字形、提取连续汉字段、按项目词典分词、汇总共现、折扣、筛选和量化。该独立衍生数据文件按 [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/) 提供，不受项目原创代码的保留权利声明限制。评测语料仅作本机评估，未加入该表。

离线处理使用 BYVoid 及 OpenCC 贡献者的 [OpenCC 1.1.9 TSCharacters 字符映射](https://github.com/BYVoid/OpenCC/blob/ver.1.1.9/data/dictionary/TSCharacters.txt)，取首个简化字。原表不随应用分发。[Apache License 2.0](https://github.com/BYVoid/OpenCC/blob/ver.1.1.9/LICENSE) 全文见下文。

`Data/Language/written.kbt` 沿用上文相同的 100,000 篇中文维基百科文章、OpenCC 字符映射及项目拼音、口语词表。使用 `Tools/Language/written.py` 复用上述分词流程，提取相邻两至三个字与后续整词的共现，过滤、折扣并量化为独立的 [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/) 衍生数据文件，署名和条目历史同上。

### 简拼词典与上下文向量

`Data/Language/initials.tsv` 与 `Data/Language/initials.kbr` 两个独立数据文件采用 [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/) 提供。它们沿用上文的中文维基百科、OpenCC、拼音词表和口语来源及署名，另取以下词表。

- [WikidataLabels，2022-01-03 版本](https://huggingface.co/datasets/rayliuca/WikidataLabels/tree/122b626f6127ca111659a4354590845b30736f9a) 的 zh、zh-cn、zh-hans 实体标签。[Wikidata 数据按 CC0 发布](https://www.wikidata.org/wiki/Wikidata:Licensing)。
- [清华大学开放中文词库](https://github.com/thunlp/THUOCL/tree/a30ce79d895d01ab5132a5c74c29703ff7efb4cc/data) 前述四表及动物、汽车、地名、美食、法律和历史名人六表。MIT 授权及署名见上文及下文全文。

补充词条经频率和词内关联过滤、简繁归一、读音匹配、人工纠正及权重调整。向量表取 LCCC-base 训练集和上文同一批 100,000 篇百科文章，提取左文及词典内目标，进行对比训练、量化、按读音编组和聚类。续词排序的两组系数也用这两份训练流拟合。文档中的外部评测数据仅在本机用于研究，未随包分发，没有用于拟合或收词。

### 本机神经排序与上下文模型

`Data/Language/neural.kbn`、`context.kbc` 和 `Context.mlmodel`（安装时使用编译版 `Context.mlmodelc`）使用前述 LCCC-base 训练集、Common Voice 三份简体中文文本和中文维基百科文章。下文列出原始来源和各自许可。另附的 `fusion.kbf` 由同一批 LCCC-base 和百科训练流上的候选特征训练，特征使用上述语言模型和搭配索引。`domains.kba` 由同一批 LCCC-base、Common Voice 和百科训练流、前述结巴词典（MIT）的词频和词性生成，包含量化的条件分布、整词频率、词条索引及有向搭配。`recall.kby` 由前述 LCCC-base 和百科训练流生成，汇总切词后末词与相邻及跳字前文的计数，剔除低频组合后量化。结巴的版权和许可见下文。上述独立的模型数据按 [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/) 提供。项目代码的保留权利声明不限制这些模型数据的许可。

[简拼排序器](Tools/Language/NeuralRank/)按整段划分，提取同一拼写下的候选列表，训练排序网络。[上下文模型](Tools/Language/Context/)训练因果注意力、单字预测与整词预测，合并查表参数并量化。应用中仅包含推理所需的字词索引和权重。训练不读取用户输入和诊断日志。评测语料与 Rime 测试程序均不随包分发。

### LCCC-base 1.0.0

[THU-COAI 的数据集说明](https://huggingface.co/datasets/thu-coai/lccc/blob/9022ba27075f75c2f59d57d7fa5f42e8d1151aec/README.md)与 [CDial-GPT 的许可文件](https://github.com/thu-coai/CDial-GPT/blob/81064865221d3503251d633f3d0b651004c938a6/LICENSE)均列明 MIT License，Copyright (c) 2020 lemon234071。完整条款见本页 [MIT License](#mit-license)。

上游[数据加载脚本](https://huggingface.co/datasets/thu-coai/lccc/blob/9022ba27075f75c2f59d57d7fa5f42e8d1151aec/lccc.py)为 `base` 指定了 `silver/lccc` 镜像。keyboard 固定使用[镜像版本 5bd582f](https://huggingface.co/datasets/silver/lccc/tree/5bd582fa28cd7143f2f9c852e08e23089d677c44)，其中 `lccc_base_train.jsonl.gz` 用于统计，`lccc_base_test.jsonl.gz` 仅供 `Tests/Regression/dialogue.py` 和 `Tests/Regression/infix.py` 评测。测试集不参与模型构建。

Yida Wang, Pei Ke, Yinhe Zheng, Kaili Huang, Yong Jiang, Xiaoyan Zhu, Minlie Huang. [A Large-Scale Chinese Short-Text Conversation Dataset](https://arxiv.org/abs/2008.03946). NLPCC 2020.

### Mozilla Common Voice

采用 Mozilla Common Voice 社区贡献的 [zh-CN 句子库](https://github.com/common-voice/common-voice/tree/12b7bd6df9ee52b594464b0d6664742619d91df1/server/data/zh-CN)中版本 `12b7bd6` 的 `cn.txt`、`sentence-collector.txt` 和 `wiki.zh-cn.txt`。这些文本按数据目录所附的 [CC0 1.0 Universal 全文](https://github.com/common-voice/common-voice/blob/12b7bd6df9ee52b594464b0d6664742619d91df1/server/data/LICENSE)提供。

## 笔画输入数据

`Data/strokes.tsv` 由 Conway 手工整理的 [Conway Stroke Data](https://github.com/stroke-input/stroke-input-data/tree/9cc6aab87b41a7ffe81734520f2ae01a0fc898dc) 生成。

- [sequence-characters.txt](https://github.com/stroke-input/stroke-input-data/blob/9cc6aab87b41a7ffe81734520f2ae01a0fc898dc/sequence-characters.txt) 由 Conway（@yawnoc）提供。Copyright 2021–2026 Conway. 原始笔顺数据和本项目改编后的笔顺数据均按 [Creative Commons 署名 4.0 国际许可协议（CC BY 4.0）](https://creativecommons.org/licenses/by/4.0/) 提供，不附加项目代码的使用限制。
- [characters-traditional.txt](https://github.com/stroke-input/stroke-input-data/blob/9cc6aab87b41a7ffe81734520f2ae01a0fc898dc/characters-traditional.txt) 由 Conway 按 [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) 提供，用于同频字排序。

keyboard 将每组候选拆成单字，按 `Data/characters.tsv` 过滤，去除重复的编码和单字组合，保留同字异码。数字 1 至 5 依次表示横、竖、撇、点或捺、折。按 `Data/pinyin.tsv` 中单字的最高权重降序排列，无单字词条的权重记为零。同权重时优先排列未标为繁体专用的字。

执行 `python3 Tools/Lexicon/strokes.py` 可从上述固定版本重建笔顺数据。离线重建时，执行 `python3 Tools/Lexicon/strokes.py 源文件目录`，该目录须含上述两个原始文本文件。两种方式均校验 SHA-256。日常构建和输入直接使用随附的笔顺数据。

## Emoji 数据与检索词

`Data/Emoji/unicode.tsv` 使用 [Unicode Emoji 18.0 的 emoji-test.txt](https://www.unicode.org/Public/18.0.0/emoji/emoji-test.txt) 和 [Unicode CLDR JSON 49.1.0](https://github.com/unicode-org/cldr-json/tree/72ac80309c11b63a0a67f64211ac10274fa49bf7/cldr-json) 中的 `cldr-annotations-full` 与 `cldr-annotations-derived-full`。两项数据均按 [Unicode License v3](https://www.unicode.org/license.txt) 提供，许可全文见下文。

按 Unicode 推荐顺序收录 3,963 条完整限定序列和 9 个可独立显示的组件，覆盖全部 3,972 个 RGI Emoji。保留变体选择符、零宽连接符、肤色修饰符与地区标签。缺省变体选择符的写法合并到对应的完整限定序列。简体中文、繁体中文和英文名称与关键词取自 CLDR，按序列合并去重。肤色组合省略与基础表情重复的通用词，旗帜补充地区名和区码。拼音由本项目的 `Data/pinyin.tsv` 按最长词匹配生成，含少量手工读音与别名。

在仓库根目录执行 `python3 -B Tools/Lexicon/emoji.py` 可重建数据。离线重建时在命令末尾追加源目录路径，将上述 `emoji-test.txt` 和六份 CLDR 文件放入该目录。将 `annotations/<语言>/annotations.json` 和 `annotationsDerived/<语言>/annotations.json` 分别另存为 `<语言>-annotations.json` 和 `<语言>-annotationsDerived.json`，语言取 `zh`、`zh-Hant` 和 `en`。脚本核对全部源文件的 SHA-256、逐项校验码点和限定形式。应用正常构建和输入不需要下载这些文件。

`Tools/Emoji/train.py` 合并上述数据与项目维护的 `Data/Emoji/modern.tsv`，按字和相邻双字学习表情关联权重，与检索键一起写入应用资源 `emoji.kbi`。重新生成词表后，执行 `python3 -B Tools/Emoji/train.py` 更新该文件。训练不读取个人输入记录。

## 英文词表和系统资源

`Data/english.txt` 是项目维护的英文常用词和技术名称列表。可选的系统词典 `/usr/share/dict/words` 由输入法在运行时读取，仓库与应用包不包含该词典。输入菜单符号由构建脚本从本机系统获取，项目自己的应用图标源文件独立保存在 `Packaging/keyboard.icon/`。

## Rime pinyin-simp

[Android PinyinIME attribution](https://android.googlesource.com/platform/packages/inputmethods/PinyinIME/+/refs/heads/main/NOTICE)

Copyright (c) 2009, The Android Open Source Project

A minimal Pinyin dictionary for simplified Chinese script, derived from Android Open Source Project PinyinIME.

The dictionary has been modified for keyboard. Its entries have been filtered, normalized, reweighted, merged with additional terms, sorted and compiled into a lookup index.

```

                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Copyright [yyyy] [name of copyright owner]

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.

```

## pinyin-pro-data

```
MIT License

Copyright (c) 2024 Chinese-Data

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

```

## Jieba

```
The MIT License (MIT)

Copyright (c) 2013 Sun Junyi

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## Unicode Unihan、Emoji 与 CLDR

```
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc.
Copyright © 2015-2024 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.

```

## MIT License

以下条款分别适用于 Yi Bai IDS、THUOCL 和 LCCC-base。

```
MIT License

Copyright (c) 2021 Yi Bai
Copyright (c) 2018 THUNLP
Copyright (c) 2020 lemon234071

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

```

## 内置千问模型与推理库

### Qwen3-0.6B-Base

Copyright 2024 Alibaba Cloud

keyboard 内置 [Qwen3-0.6B-Base](https://huggingface.co/Qwen/Qwen3-0.6B-Base) 的社区量化版本。[mradermacher](https://huggingface.co/mradermacher/Qwen3-0.6B-Base-GGUF/tree/b8b11a6dbbb14c739e25018f3f77abac860c28f4) 将 Qwen 团队的原始模型转换为 GGUF 格式并以 Q4_K_M 量化。原文件 `Qwen3-0.6B-Base.Q4_K_M.gguf` 随包改名为 `model.gguf`，内容未改动。

原始模型及该量化版本均采用 [Apache License 2.0](https://huggingface.co/Qwen/Qwen3-0.6B-Base/blob/da87bfb608c14b7cf20ba1ce41287e8de496c0cd/LICENSE)，许可全文见上文 [Rime pinyin-simp](#rime-pinyin-simp) 一节。

### llama.cpp 与 ggml

本机推理使用 [llama.cpp b7928](https://github.com/ggml-org/llama.cpp/releases/tag/b7928) 发布包 `llama-b7928-bin-macos-arm64.tar.gz` 中的 `libllama`、`libggml` 及相关动态库。随包保留的 `llama-LICENSE` 原文如下。

```text
MIT License

Copyright (c) 2023-2026 The ggml authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## keyboard v19 本地模型

`memory.kbm` 与 `mix.kbj` 使用上文列出的 LCCC-base 与中文维基百科训练流，沿用「本机神经排序与上下文模型」中独立模型数据的署名与 [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/) 许可。融合层还使用下文扩展整词索引的特征及本机 [Qwen3-0.6B-Base](https://huggingface.co/Qwen/Qwen3-0.6B-Base) 生成的候选分数。

`expert.kbe` 由 [chinese-ime-lm](https://github.com/metasequoiaime/chinese-ime-lm) 的 25M 按键重排模型离线投影、蒸馏和量化得到。keyboard 使用前述 LCCC-base、Common Voice 中文文本 `cn.txt` 和项目拼音词表选取上下文、训练长前文投影，并修改了表示方式和推理实现。上游的 Apache License 2.0 全文见本文件，原始 NOTICE 和 model.json 亦随源码保留在 Tools/Language/Expert 中。

Trained on the Chinese portion of C4 (ODC-BY, https://huggingface.co/datasets/allenai/c4), FineWeb-2 (cmn_Hani) (ODC-BY, https://huggingface.co/datasets/HuggingFaceFW/fineweb-2), LCCC (MIT, https://github.com/thu-coai/CDial-GPT) and synthetic one-sided chat messages written by DeepSeek deepseek-v4-pro for this project (neural/teacher/gen_chat.py) (DeepSeek Terms of Use, outputs assigned to the user and usable to train other models, https://cdn.deepseek.com/policies/en-US/deepseek-terms-of-use.html).

```text
chinese-ime-lm
Copyright 2026 chinese-ime-lm contributors

本产品包含由 chinese-ime-lm 项目开发的软件，以 Apache License 2.0 授权。

————————————————————————————————————————

模型权重的语料署名

本仓库发布的模型权重使用以下语料训练。各语料的许可均要求署名随衍生成果传播；
该署名同时写在权重文件的 safetensors `__metadata__` 头的 `attribution` 字段中，
以保证它无法与权重分离。再分发权重时必须保留该字段。

- C4 中文部分（ODC-BY）
  https://huggingface.co/datasets/allenai/c4

- LCCC（MIT）
  https://github.com/thu-coai/CDial-GPT

- FineWeb-2 中文（cmn_Hani）部分（ODC-BY）
  https://huggingface.co/datasets/HuggingFaceFW/fineweb-2

按键重排模型（`rerank-v1` 起，ORT 格式的 `lm_step.ort`）不是 safetensors，署名写在 ONNX 图的
元数据 `attribution` 字段里（ORT 格式保留它），同一句话也写在随模型发布的 `model.json` 中。
再分发时两处都必须保留。

按键重排模型从 `rerank-v2` 起另用了合成数据：DeepSeek deepseek-v4-pro 为本项目生成的单人连发聊天（neural/teacher/gen_chat.py）。DeepSeek 使用条款把生成内容归用户，并允许用来训练其他模型，没有相同方式共享的义务。这部分在署名里标明是合成的。
  https://cdn.deepseek.com/policies/en-US/deepseek-terms-of-use.html

————————————————————————————————————————

评测数据

eval/quanpin-words-v1.tsv 中的用例派生自 MSIME 引擎的示例全拼词库，该词库以
MIT 许可发布。

eval/sentences-v1.tsv 为本项目原创。

————————————————————————————————————————

可选语料

corpus/fetch.py 另外支持从以下来源构建语料。它们带有 share-alike 义务，
本仓库发布的权重不使用这些来源；自行使用时请自行承担相应义务。

- 中文维基百科（CC BY-SA 4.0）
- MDN Web Docs 中文翻译（CC BY-SA 2.5）
- Kubernetes 文档中文版（CC BY 4.0）
- TensorFlow 文档中文版（Apache-2.0）
```

## v19 扩展整词索引 KBX1

`Data/Language/expanded.kbx` 沿用上述 LCCC-base 1.0.0 训练集、中文维基百科贡献者的 100,000 篇文章、OpenCC TSCharacters 映射、项目拼音与口语词表以及首字母词表。各来源的署名、版本、许可和维基百科条目历史见上文。新增来源为 Xiaofeng Shi、Lulu Zhao、Hua Zhou、Donglin Hao 的 [IndustryCorpus: Multilingual Multi-Industry Pre-Training Data](https://huggingface.co/datasets/BAAI/IndustryCorpus/tree/55ffbb7efe6dc36b49e2a03874d2bdb1c7161051)（2024，BAAI）。数据集卡片标注 Apache License 2.0，许可全文见上文。网页原文仍受各自权利和条款约束。

项目取中文情感、计算机、影视、科技、编程和人工智能六个分区的有限切片，清洗、简化、去重并分词，汇总前文和词表内 2 至 4 字词的重复共现，折扣、剪枝并量化。[构建文档](Docs/Expanded-v19.md)和[切片清单](Tools/Language/Expanded/industry.tsv)记录加工过程及输入指纹。仅发布独立的统计索引，按 [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/) 提供，不随包分发源网页、原始对话或逐条样本。该索引的许可不改变来源内容的既有权利。
