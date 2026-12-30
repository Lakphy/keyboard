# 本机长上下文模型

模型文件见 [Data/Language](../../../Data/Language/)。普通构建只编译 Core ML 模型。训练复现需要已校验的 [LCCC 与 Common Voice](../corpus.py) 原始训练输入和 [zh.txt](../articles.py)，详见[数据来源与许可](../../../THIRD_PARTY_NOTICES.md)。不要添加用户日志或评测材料。

在仓库根目录的独立 Python 3.13 环境中执行以下命令。最后一步会重写仓库内的两个模型文件，重新训练前应保留原件以便比对。

```sh
python3 -m pip install torch==2.16.0 coremltools==9.0 numpy==2.6.0
mkdir -p build/neural
python3 -B Tools/Language/NeuralRank/samples.py build/neural
python3 -B Tools/Language/Context/train.py
python3 -B Tools/Language/Context/words.py
python3 -B Tools/Language/Context/export.py
swift test --filter ContextWorkspaceTests
```

- 先取两路各至多 32 万段，截到 49 个字、去重、固定种子打乱，得到 613,886 段。首 4,096 段保留用于同源检查。每步抽 128 段，每段有放回抽 8 个位置，16,000 步共抽 16,384,000 次。未知目标不计损失。抽样次数包含重复位置。
- 单层 Transformer 的隐藏维度为 96，四个头分别用不同的相对距离惩罚，前馈维度为 192。上下文最长 48 字，单字输出有 4,096 类，含未知类。随后冻结编码器，使用简拼训练流内 1,501,725 个位置的至多 12 字前文，另训 8,192 类常用多字词输出。训练输出层时只用已分组的训练部分。两个训练阶段使用了重合的原始语料，内部验证不可作为独立盲测。
- KBC2 将每字的嵌入和 Q、K、V 折叠为四行，各行独立做对称 Int8 量化。前馈权重用 Float32，两个输出矩阵共用按行 Int8 格式，单字和词语的概率分别归一化。Core ML 投影采用相同反量化权重，CPU 计算。模型内部的版本标识须与 KBC2 一致。
- 在 Apple Silicon 上用 MPS 训练，浮点训练不承诺逐字节相同。coremltools 9.0 会提示此 PyTorch 版本未在官方验证列表。导出器仅用神经网络构建器写全连接矩阵，不依赖 PyTorch 图转换器。单测用固定输入检查 Swift 与训练检查点的误差，并在临时目录编译 Core ML 模型对比全部输出。
