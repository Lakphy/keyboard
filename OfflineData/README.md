# keyboard 离线归档

从 0.16.0 起，源码构建需要千问组件。已导入私有快照时，可在禁止对外 IP 连接的环境里只恢复构建所需的 9 个文件，随后构建并测试。

```sh
Tools/Offline/run.sh python3 -B Tools/Offline/archive.py stage --group qwen
make offline-verify
```

`qwen` 从已有的 `language` 分组中选取模型、库归档和头文件，合计 426,980,029 字节。工作副本位于 `build/v19/qwen/`。构建会重新编译评分程序，不使用归档里的历史程序、训练语料或个人输入记录。准备好组件后，用 `Tools/Offline/run.sh make package` 生成临时签名的 ZIP。若只有公开源码，可在断网前运行一次 [`make qwen-assets`](../Docs/Development.md#构建与预览) 获得相同组件。

**换机或重装前请先导出私有包。** 默认克隆 GitHub 只会得到源码、基础模型成品、工具和校验清单。千问权重、原始语料和评测分片在本地 Git 引用里，不会随普通的 main 分支推送或克隆。删除整个本地仓库前，务必在另一存储设备保留经过校验的导出包。

## 存放位置

| 位置 | 内容 |
|---|---|
| `Data/` 和 `Sources/KeyboardPinyin/Resources/` | 26 份构建资源，包括 16 份语言模型或索引、词表和 Emoji 索引。由源码分支跟踪。 |
| [manifest.json](manifest.json) | 按路径列出的 SHA-256、字节数、执行权限和 Git 数据块。应用资源也单独记录摘要。 |
| `refs/keyboard/offline/<清单的 SHA-256>` | 本地 Git 的独立快照。每块最大 64 MiB，相同块只存一份。引用可用 `git for-each-ref refs/keyboard/offline` 查看。 |
| `OfflineData/files/` | 可从快照恢复的独立工作原件。子目录 `build/` 复用历史路径，与项目根目录下的 `build/` 不同。 |
| `build/` 和 `.build/` | 可改写的训练副本、安装备份、实验和编译输出。新增实验和安装备份不会自动进入快照。 |

本次归档共 2,046 个文件，原始大小 23.09 GiB。包括[词表原件](../Tools/Offline/lexicon.txt) 42 份、[语言模型训练](../Tools/Offline/language.txt) 1,229 份、[独立评测](../Tools/Offline/language-eval.txt) 610 份、[历史实验](../Tools/Offline/experiments.txt) 131 份和[离线环境](../Tools/Offline/environment.txt) 34 份。快照保留项目实际使用的原始文件、分片及相关材料。语料来源、版本和处理方式见[第三方说明](../THIRD_PARTY_NOTICES.md)和[训练文档](../Docs/Training-v19.md)。

核验通过后，清理仓库根目录的构建缓存不会影响 Git 快照。不要按目录名递归删除所有 `build`，这样会同时删掉提取目录下同名的归档原件。未归档的工作数据和安装备份仍需单独保留。

原文、打分记录和部分研究评测输入仅供私有复现。不要公开分享导出包或对外镜像全部引用，也不要把提取目录强制添加到源码分支。私有引用将数据与日常分支隔离，内容没有加密。迁移时请使用受控存储。

## 现有仓库的核验与恢复

在仓库根目录执行。校验与恢复脚本仅需 Git、Python 3.9 以上版本及标准库。

```sh
python3 -B Tools/Offline/archive.py info
make offline-check
make offline-restore
```

`offline-check` 按清单读取 Git 块，验证还原字节，并核对已提取的文件和部署资源。即使提取目录被清理也可以检验 Git 快照。恢复会补齐缺失文件，遇到不一致的副本会停止并报告位置，请先保留自己的改动。需要复查训练过程时再执行 `make offline-stage`，它将材料独立复制到训练脚本预期的工作路径，不会让工作文件与归档共享可写的硬链接。

只恢复一部分时可多次指定 `--group`。独立评测和实验候选不参与训练。

```sh
python3 -B Tools/Offline/archive.py restore --group environment
python3 -B Tools/Offline/archive.py stage --group lexicon --group language
```

## 导出与离线迁移

先把源码和清单提交到本地 Git。导出命令打包当前提交的完整历史、已经合入的 `v*` 发布标签和匹配的私有快照，不包括未提交改动。输出路径需指向新文件。以下示例将文件写到已挂载的私人备份盘，请按实际位置修改路径。请使用支持大于 4 GiB 单文件的格式。

```sh
make offline-export OUTPUT="/Volumes/Backup/keyboard.bundle"
```

保存命令打印的 SHA-256。迁移后使用 `shasum -a 256` 比对。下列命令在**新建目录**中恢复源码和私有引用，无须连接 GitHub。只执行普通 clone 会遗漏私有引用。

```sh
bundle=/Volumes/Backup/keyboard.bundle
shasum -a 256 "$bundle"
mkdir keyboard-restored && cd keyboard-restored
git init -q
git bundle verify "$bundle"
git fetch --tags "$bundle" HEAD:refs/remotes/bundle/source \
  'refs/keyboard/offline/*:refs/keyboard/offline/*'
git checkout -b restored refs/remotes/bundle/source
make offline-check
Tools/Offline/run.sh python3 -B Tools/Offline/archive.py stage --group qwen
make offline-verify
```

导出文件自身不需要安装 Git LFS。还原与训练建议使用 APFS。此次 Git 仓库约 6.9 GiB，原件按文件去重后约 12.84 GiB。恢复时还需为编译结果、训练中间文件及备份包预留空间。支持写时复制的磁盘会共享未改写的数据块。已有归档的本地仓库无需额外导出即可离线复现。

## 复算与环境

本次环境为 Apple Silicon、macOS 27.4、Xcode 27.3、macOS SDK 27.3 和 Swift 6.4.4。需提前安装匹配的系统与完整 Xcode，并在已登录的图形桌面运行 AppKit 测试。恢复脚本不安装系统组件，不注册输入源。

1. 依照[环境说明](../Tools/Offline/environment.md)准备 CPython 3.13.3。私有快照包括安装包、签名文件、29 个锁定的 wheel 和 zstd 源码。
2. 在新目录中运行下面的命令。模型检查在临时目录里进行，不写入当前的部署模型。
3. 如需从头训练，另在独立工作副本按[语言模型离线复现](../Tools/Offline/language.md)执行。训练命令可能重写其工作副本中的文件。

```sh
make offline-restore
Tools/Offline/run.sh Tools/Offline/environment.sh train
Tools/Offline/run.sh Tools/Offline/environment.sh expert
make offline-models
```

`offline-models` 在临时目录重建并逐字节核对 24 份生成资源。其余两份是项目直接维护的 `Data/english.txt` 与 `Data/Emoji/modern.tsv`，由 `offline-check` 验证。每个步骤均已在本机断网环境中通过。

| 验证程序 | 比对内容 |
|---|---|
| [lexicon_check.py](../Tools/Offline/lexicon_check.py) | 从固定词表和 Unicode 数据重建 6 份拼音、汉字、笔画、简拼和 Emoji 资源 |
| [tables_check.py](../Tools/Offline/tables_check.py) | 复用归档的语料计数和权重，重建 8 份词表和索引 |
| [model_check.py](../Tools/Offline/model_check.py) | 从检查点、投影和组件权重导出 6 份资源，校验教师分数并重训融合层，共 7 份 |
| [retrieval_check.sh](../Tools/Offline/retrieval_check.sh) | 从对话、百科和行业材料重建 2 份检索索引 |
| [neural_check.sh](../Tools/Offline/neural_check.sh) | 从归档的样本位置和当时的候选生成代码重训 1 份简拼排序模型 |

上述检查没有执行所有模型从零开始的梯度训练。整词权重需要原始 MPS 量化路径。不同芯片、库版本和并行运算次序可能改变重训字节。项目保留了可直接构建的发布版本，无法从外部教师模型追溯其未公开的全部预训练语料。

`Tools/Offline/run.sh` 使用 macOS 的 sandbox-exec 禁止子进程对外建立 IP 连接，保留本地 IPC。外层沙盒运行 SwiftPM 时会关闭重复的内层沙盒。正式发布的开发者身份签名、公证、个人偏好、学习记录、诊断数据、密钥和系统自带词典不在归档中。离线构建采用本机临时签名。

## 新建快照

检查五组清单后，在可信的、已准备好训练输入的仓库中运行 `python3 -B Tools/Offline/archive.py capture`。清单列出的目录会递归读取，更新前应检查新增文件和使用权限。脚本优先读取当前工作输入，提取目录有不同内容时拒绝覆盖。新清单对应新的本地引用，旧引用保留。随后运行 `make offline-check` 并将新清单和对应代码一起提交。日常验证、构建和恢复均不需要重新捕获。
