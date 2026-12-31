# 构建与测试

[项目首页](../README.md) · [按键与个人词库](Usage.md) · [第三方数据](../THIRD_PARTY_NOTICES.md)

本页记录项目的构建和验证过程。使用权限见[项目权利说明](../README.md#权利说明)。

## 开发环境

- 目标系统为 macOS 27。[Swift 包](../Package.swift)要求 Swift tools 6.3 或更新版本，打包需要完整的 Xcode 27 和 macOS 27 SDK。
- 0.10.2 在 Apple Silicon、macOS 27.4、Xcode 27.3、Swift 6.4.4 和 macOS 27.3 SDK 上验证。
- 回归脚本和可选的词库重建脚本需要 Python 3.9 或更新版本。常规构建直接读取仓库内的词表，无需下载训练数据、安装第三方包或配置密钥。

## 构建与预览

从 0.16.0 起，DMG 和 ZIP 都包含本机千问。**只有从源码构建才需要准备组件。** 首次克隆或清空 `build/` 后，在项目根目录执行以下命令。

```sh
make qwen-assets
make app
make preview
```

`make qwen-assets` 从 Hugging Face 和 GitHub 获取固定版本的 Qwen3-0.6B-Base Q4_K_M 模型、llama.cpp b7928 库归档和头文件，共约 427 MB。[准备脚本](../Tools/Language/LocalQwen/prepare.sh)逐件校验 SHA-256，复用 `build/v19/qwen/` 中通过校验的文件。后续可直接运行 `make app`。构建缺少合格组件时会停止，不会自动联网或生成缺少模型的安装包。不要把缓存加入版本控制。

已有[离线归档](../OfflineData/README.md)时，可用 `python3 -B Tools/Offline/archive.py stage --group qwen` 代替下载。准备好组件后，运行 `make offline-verify` 可在禁止对外 IP 连接的环境里执行构建与验证。

`make app` 生成 `build/keyboard.app`，这是独立安装助手（`org.lakphy.keyboard`）。它在 `Contents/Helpers/keyboard.app` 内嵌签名的输入法（`org.lakphy.inputmethod.keyboard`），其中包含输入服务、词库索引、中文和英文资源、[应用图标](../Packaging/keyboard.icon)及[菜单图标](../Tools/Icons.swift)。[浅色和深色预览](Icons/keyboard.png)展示这两类图标。构建只使用本机临时签名。

`make preview` 打开独立的试打窗口，无需安装或切换系统输入源。试打使用内存设置，不读写个人词库、学习记录或诊断数据，不启动千问进程。直接打开 `build/keyboard.app` 可以体验安装流程，点击「安装并启用」才会向系统添加输入法。

预览和应用自检不记录日常诊断。已安装的输入源可从设置中打开「诊断」，也可通过命令行查看[本机汇总与指标定义](Diagnostics.md)。

## 验证

[v26 输入延迟复测](Performance-v26.md)包含 keyboard 与 Apple 简体拼音的前台配对数据、三版引擎耗时和复测命令。[内置千问复测](Qwen-v21.md)覆盖新装、预热与连续打字。实机对照需独立运行，会临时切换前台应用和输入源。

在已登录图形桌面的 Mac 上运行 `make verify`。此命令不会安装输入法或更改当前输入源。它依次执行下表前六项。

| 命令 | 检查内容 |
| --- | --- |
| `make test` | 版本与草稿保护、引擎、选词会话、设置、学习记录、视图布局及 NSTextView 交互 |
| `make check` | 安装助手与输入法签名、内置千问文件摘要和实际评分、临时目录安装、试打词库、图标引用、独立连接名的 IMKServer 和 48 轮跨帧交互 |
| `make check-mixed` | 对照加入英文前后的拼音候选和预编辑文字，逐条校验词库中 j、q、x 后的 v 和 u 拼写，并验证所有笔顺编码的汉字候选和消耗长度。详见[混排记录](English/mixed.md) |
| `python3 -B Tests/Regression/replay_check.py .build/release/keyboard-tool build/pinyin.kbd build/contexts.kbl` | 用合成序列检查学习顺序、预测因果关系和换场隔离 |
| `python3 Tests/Regression/compare.py` | 80 组拼音固定样本，检查首选和前七项命中数 |
| `python3 Tests/Regression/association.py` | 240 组固定样例，分开统计拼音、同音消歧和续词。[词库重建、原生对照和训练重合审计](Association-v2.md) |
| `python3 Tests/Regression/field.py` | 60 组常用输入。加 `--cases holdout` 可复测另 30 组已公开的历史样本 |
| `python3 -B Tests/Regression/blind.py --prepare` | 校验已缓存的外部语料、排重记录、词界与任务清单。[首次准备](../Tests/Regression/blind.md) · [整词与个性化评测](Association-v3.md) |
| `python3 -B Tests/Regression/holdout.py --prepare` | [新语料、训练排重与简拼任务](../Tests/Regression/holdout.md) · [续词与简拼成绩](Association-v4.md) |
| `python3 -B Tests/Regression/v5.py --prepare` | [四源独立语料、整段排重、同码消歧和顺序回放](../Tests/Regression/v5.md) · [本轮结果与复现](Association-v5.md) |
| `make bench` | 逐键、有前文转换加续词、静态续词和启用内存学习的续词四组各运行 4,560 次查询，汇总分位数，不计跨进程通信和绘制耗时 |
| `.build/release/keyboard-tool query build/pinyin.kbd kaixin jsj` | 查看分词结果与前十个候选 |

单独运行 Python 回归脚本和查询工具前需要先执行 `make app`。固定样本只用于追踪回归，不能代表日常输入的总体准确率。

## 分发包

运行 `make package` 生成临时签名 ZIP，或运行 `make release` 生成 DMG、ZIP、发布说明和校验和。详见[打包与发布](../RELEASING.md)。

## 安装和移除

| 命令 | 对系统的影响 |
| --- | --- |
| `make status` | 查询当前输入源和 keyboard 的启用状态 |
| `make install` | 安装到当前用户的 `~/Library/Input Methods/keyboard.app` 并注册。可在「系统设置 → 键盘 → 文字输入 → 编辑」手动添加 |
| `make enable` | 完成安装、注册和启用，保留已有输入源。可在菜单栏选择 keyboard |

图形助手在更新时会在输入法目录下保留一份隐藏备份 `.keyboard-previous`。命令行更新时，[安装脚本](../Scripts/install.sh)校验旧包标识，在 `build/backup.*/previous-bundle` 保留上一版本。旧输入服务仍在运行时可能需要注销后重新登录。

移除前切到其他输入源，在系统设置中移除 keyboard，再把上述应用包移到废纸篓。如曾使用图形助手，可一并移除「应用程序」中的 keyboard 和隐藏备份。个人词库仍保存在[用户数据目录](Usage.md#用户词库)。

## 代码结构

| 模块 | 职责 |
| --- | --- |
| [KeyboardCore](../Sources/KeyboardCore) | 为各文本客户端管理独立会话，处理组合、分段、撤销、翻页和选词。候选消耗长度按原始输入字符数计算，系统光标位置按 UTF-16 计算 |
| [KeyboardPinyin](../Sources/KeyboardPinyin) | 编译只读索引，以内存映射查询词库，使用动态规划分词。分层处理基础词库、个人词条和学习偏好 |
| [KeyboardEnglish](../Sources/KeyboardEnglish) | 处理独立英文补全和小写混排，区分英文补充项与可以学习的拼音选择 |
| [keyboard](../Sources/keyboard) | 对接 InputMethodKit，处理按键、预编辑、窗口定位与 SwiftUI 候选视图 |
| [KeyboardPreferences](../Sources/KeyboardPreferences) | 设置、词条校验、导入导出、搜索和原子保存 |
| [KeyboardTool](../Sources/KeyboardTool) | 离线构建索引、查询和运行基准测试 |

[转换接口](../Sources/KeyboardCore/Conversion.swift)将语言引擎与界面分开。`ConversionEngine` 定义输入、转换、学习和标点，`CandidateRefining` 负责分类与声调，`CandidateMixing` 在候选生成后合并其他词表。新增语言还要在 Runtime 中选择引擎，为 InputSession 添加需要的按键映射，并在 [Info.plist](../Packaging/Info.plist) 和本地化资源中登记输入模式。

## v19 模型与复测

普通构建直接打包已训练的资源。仅在重建时需要 Python 训练环境。[训练与导出](Training-v19.md)列出数据、命令和校验方式。[引擎报告](Engine-v19.md)记录早期版本的简拼、无按键续词与跨篇学习。[千问复测](Qwen-v20.md)记录拼音候选、纠错、上屏后预测与按键耗时的对照。

## 词库

[拼音词库](../Data/pinyin.tsv)含 327,680 条记录。构建时还会拼接[会话词条](../Data/Language/conversation.tsv)的 769 条记录和[口语扩展](../Data/Language/spoken.tsv)的 479 条记录，共 328,928 条。离线编译时忽略以 `#` 开头的来源注释。重建词库时，脚本优先读取已恢复的离线原件，核对 SHA-256。没有本地原件时可以按固定版本下载。数据格式、来源和顺序见[词库说明](../THIRD_PARTY_NOTICES.md)。

[引擎架构与评测](Engine-v6.md)说明拼写前缀表、整句路径搜索、短语权重、个人学习和长词补全分别如何影响候选。[第七轮评测](Engine-v7.md)记录低频混拼、同码纠错、个人简拼与书面搭配模型的验证方法。[第八轮评测](Engine-v8.md)说明如何复测句尾首字母、漏键、短词干补全和临时改选。[v12 引擎](Engine-v12.md)说明本机小模型和跨会话偏好。[v13 引擎](Engine-v13.md)记录简拼和续词召回、跨篇评测、两次盲测及性能复核。回归测试要使用与被测程序配套的索引和模型。

[笔顺表](../Data/strokes.tsv)含 17,990 个字、38,727 组编码。运行 `python3 Tools/Lexicon/strokes.py` 可按固定版本和当前词频重建。应用在后台从包内加载索引，按笔画位置对位图取交集，优先显示完整笔顺，再按词频列出前缀匹配，去重后最多保留 128 项。输入 u 后的字母不符合笔画规则时恢复正常查词。相同编码的个人词条优先。笔画短码与英文完整词重合时，两种候选共用列表。

当前支持首音节声调筛选及按部件查询。多音字根据字表记录的读音匹配，缺少结构数据的字无法通过拆字查找。浏览器、终端和编辑器对预编辑的处理可能不同。

## v26 个人学习

[个人学习说明与复测](Personal-v26.md)列出了开关、保存范围、满容量基准以及 v19 和 v26 的配对回放结果。常规构建无需准备外部语料。学习与应用场景测试使用独立目录，不依赖系统用户的输入记录。
