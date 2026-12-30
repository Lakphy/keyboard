# v19 本机千问与离线教师

本轮有两条独立路径。开发时用公开训练语料离线计算候选分数，给本机小模型提供训练信号。另有一项可选功能，在上屏后用本机千问给多字续词打分并提出新词。两者共用同一个 [C++ 评分程序](../Tools/Language/LocalQwen/score.cpp)，均不使用网络推理服务。普通应用构建、安装和启动都不下载千问，不链接外部推理库。实时增强默认关闭。

## 手动准备

需要 Apple Silicon、Xcode 命令行工具和 macOS 27。以下命令均从项目根目录执行。模型需要另行获取，准备目录内的缓存与编译结果合计约 850 MiB，临时解压还需要额外空间。只有显式指定 `--fetch` 的命令会访问 Hugging Face 与 GitHub。

```sh
# 仅供开发复测，输出到 build/v19/qwen/runtime
Tools/Language/LocalQwen/prepare.sh --fetch

# 使用已校验的下载缓存，单独为当前用户准备资源
Tools/Language/LocalQwen/prepare.sh --install
```

只需个人使用时可直接执行 `Tools/Language/LocalQwen/prepare.sh --fetch --install`。脚本会将资源放入 `~/Library/Application Support/keyboard/LocalQwen`，不会更改开关。安装后重新打开 keyboard 设置，先开启「上屏后显示联想词」，再开启「本机千问增强」。两个开关中任意一个关掉，都会停止辅助进程。学习开关与千问相互独立。如安装目录已存在，脚本会停止，避免覆盖已有安装。更新前先关闭功能，将原目录移到其他位置再准备。移除功能时，关闭开关后只需移走这个目录。普通学习文件位于上一级目录。开发版可显式指定 `KEYBOARD_QWEN_DIR`，发布版忽略该变量。

[准备脚本](../Tools/Language/LocalQwen/prepare.sh)锁定并逐一校验以下输入。

- [Qwen3-0.6B-Base](https://huggingface.co/Qwen/Qwen3-0.6B-Base) 的 [mradermacher 社区 Q4_K_M 量化](https://huggingface.co/mradermacher/Qwen3-0.6B-Base-GGUF/tree/b8b11a6dbbb14c739e25018f3f77abac860c28f4)，Apache 2.0。GGUF 共 396,704,960 字节，SHA-256 为 `1c728e4fe4abb28cde33b59cd66396e62b2ef755f53db44cdb54e9655b863782`。
- [llama.cpp b7928](https://github.com/ggml-org/llama.cpp/releases/tag/b7928) 的 Apple Silicon 发布包与相同标签的头文件，MIT。压缩包 SHA-256 为 `4b344f7970564818e2e47d80a0565a90bd417cfea7d06bf11ae8fd4199b22823`。脚本只保留所需动态库、许可证和本机编译的辅助程序。不会启动 HTTP 或 RPC 服务。

## 本地续词路径

[Swift 入口](../Sources/keyboard/LocalQwen.swift)只接收经上层确认的 4–48 个连续基本汉字和至多 9 个原始候选。另行拒绝含常见敏感词的上文。敏感过滤不能识别全部私人信息。辅助程序接收上文与其中 2–4 字候选，后者可能受本机个人学习影响。它使用标准输入与输出的匿名管道，不将上文放进进程参数，不读取编辑器周边内容、个人学习文件或诊断记录，不在请求间续写会话。每个请求重建推理上下文，进程空闲两分钟后关闭。

[进程管理](../Sources/keyboard/LocalQwenProcess.swift)在独立队列检查目录及文件归属、写权限、符号链接、模型和各动态库的固定 SHA-256，同时验证本机辅助程序的摘要、代码签名与标识。辅助程序是由准备脚本在本机临时签名的，摘要也由本机保存。此机制可检测意外损坏，不能证明源代码经过外部公证，无法防御有权替换当前用户文件和校验清单的进程。请仅使用可信的项目源码和工具链。

模型未就绪时本次直接保留原结果。输入法维持上屏后约 155 毫秒的原有展示时机。热启动时在这一时段的最后 65 毫秒内尝试评分，扣除普通引擎耗时后不足 15 毫秒则跳过。候选条按独立计时器展示一次，迟到的结果不会延迟首帧或更改已经显示的选项。继续打字、光标移动、关闭增强或切换输入框时会丢弃过期结果。独立命令行复测的默认等待上限为 220 毫秒。

相同时刻至多处理一次实时评分。界面超时或请求取消后，后台会读取并丢弃已经发出的那一条回复，在此期间直接使用普通引擎，不排队，也无需重载模型。辅助进程超过两秒仍未回复时会被关闭。进程异常或启动校验失败后暂停重试一分钟。设置中的组件可用状态只检查文件是否齐全、大小和基本权限，实际校验在后台启动时完成。

1. 将已确认的前文作为独立的词元序列，候选另行切成词元。相同前文只计算一次，各候选分支独立，不读取其他候选。累加每个候选全部词元的条件自然对数概率。这是固定上屏边界的打分近似，未对跨边界词元切分的所有可能性做概率求和。
2. 只在实时模式查前文输出的前 64 个词元，至多保留 12 个完整的 2–4 字汉字词元。过滤低分、重复、敏感和部分不合适的词。最终至多引入两个。多词元的新词需要先由原引擎提供才能得到整词评分。
3. 保留原前两项及现有单字位置。按字数平方根修正整词负对数的长度偏差，结合原先排名重新排列其余多字候选。缺失、格式有误、失败或无法及时返回时，沿用普通结果。模型不会自动提交或改写正文。

## 开发复测

```sh
d="$PWD/build/v19/qwen"
KEYBOARD_QWEN_TEST_DIR="$d/runtime" swift test --no-parallel --filter 'LocalQwenTests|PredictionSessionTests'
swiftc -O -swift-version 6 -parse-as-library Sources/keyboard/LocalQwen*.swift \
    Tools/Language/LocalQwen/latency.swift -o "$d/latency"
"$d/latency" "$d/runtime"
```

Apple M1 Pro 16 GB 本机使用四种合成上文和固定候选，第一条热身后重复 40 次，[脚本](../Tools/Language/LocalQwen/latency.swift)测量 Swift 调用、管道、模型推理及候选合并。最终一次运行中位数 18.08 毫秒，P95 为 23.11 毫秒，最大 142.09 毫秒，进程预热约 0.78 秒。此前两次开发复测的 P95 分别为 47.64 和 57.16 毫秒，初次 GPU 初始化曾超过 10 秒。超过展示窗口的请求会直接使用原候选。这些数字只涵盖本机评分路径，不能据此推断逐键时延、屏幕显示时延或开放语料准确率。

同次复测又交替执行 12 次 3 毫秒超时和 12 次约 3 毫秒后主动取消。24 次均未使用过期结果，随后 24 次有效请求都在同一预热进程得到了预期候选。为检查忙时行为，复测脚本在排空期间每隔 10 毫秒再次尝试，累计跳过 39 次。真实输入法遇忙直接展示普通结果，不轮询。

在「我正在修改桌面」之后，固定词元边界的「背景」与「北京」条件对数分数分别约为 −3.10 和 −12.47。「帮我把文件发到」的测试候选没有「群里」，本地模型成功将它补入。这些是机制示例，不能代替盲测。

## 离线教师

用[候选提取程序](../Tools/Language/Fusion19/teacher.swift)从公开训练流构造候选组，必要时补充训练目标。这个候选池只供训练，不能用来估计产品召回率。教师只接收上文和候选，不接收正确答案标记。开发时使用 Metal 加速，按每批最多 512 个词元、128 条分支并行计算，保留原始顺序。生成的 TSV 每行首列为左文，后续每个分数与输入对应列的候选一一匹配。

```sh
d=build/v19/qwen
"$d/runtime/score" --teacher "$d/runtime/model.gguf" \
    <build/v19/fusion/teacher.tsv >"$d/teacher-scores.tsv"
python3 -B Tools/Language/LocalQwen/check.py build/v19/fusion/teacher.tsv "$d/teacher-scores.tsv"
```

实跑 20,000 个上文、142,817 个候选，约 187 秒。已逐行核对上文、候选个数和分数范围。具体使用多少分数取决于学生训练的位置及候选交集。GPU 归约顺序、批大小及软件版本均可能改变低位浮点结果。

| 本次开发缓存 | SHA-256 |
|---|---|
| teacher.tsv | `3b72bd040f7739d074b7617987bf09eb8bfc08a3ae2c49c4f24b7e2e68da86c3` |
| teacher-scores.tsv | `cb8aea2c93e417938787df0a331cbf296eb70c675a7dd9ea8c8360709b34d3ac` |

从未将用户输入或本轮盲测样本送给教师。公开基模的完整预训练数据不可核验，因此无法排除预训练和外部评测材料的重叠。

## 追加实验复测

[主报告](Engine-v19.md)区分了预注册的内置盲测和同批样本的追加试验。以下命令需要原版冻结产物、独立评测缓存、已安装的可选组件以及带 NumPy 的 Python。辅助脚本会核验原始报告、事件和模型指纹。脚本只把左文与原有候选送入评分接口，正确答案用于返回后的比较。原文、聚类和逐例结果留在被忽略的工作目录。

```sh
d=build/v19/qwen
python3 -B Tests/Regression/v19_optional.py
xcrun swiftc -parse-as-library -O -swift-version 6 Sources/keyboard/LocalQwen*.swift \
  Tools/Language/LocalQwen/evaluate.swift -o "$d/evaluate-v19"
"$d/evaluate-v19" "$HOME/Library/Application Support/keyboard/LocalQwen" \
  "$d/optional-events" <"$d/novel.tsv" >"$d/novel-result.tsv"
python3 -B Tests/Regression/v19_optional_summary.py "$d"
```

前九以每条实际给出的整行计分。1,664 条原始候选有九项，另两条只有两项。完整的输入清单 SHA-256 为 `ca6149826956e250fab98dde0e922b6e9d6d16c7912a442fa3753078da7b13f0`。按来源分层，在来源内以对话、文档或原始记录为单位进行 5,000 次配对重抽样。区间没有校正多重比较。脚本测的是真实进程返回和 Swift 合并，未测候选窗绘制、实际停顿分布或真实使用者是否选词。超时会影响结果，复测数字可能略有浮动。

### 关于连续请求

开发时用历史题固定抽取了 1,536 条，核对请求是否及时返回。最初的压测在前一次超时后立刻提交余下的例子，忙碌中的进程会直接退回内置引擎，当次只有 525 条获得回答。该结果保留为高并发压力下的限制。正常输入中，下一次联想需要新的上屏和停顿。为避免离线压测在排空上一条时重复计入大量过早请求，另测两种协议。

- [等待计算排空再判定](Benchmarks/engine-v19-qwen-development.tsv)把接口等待上限放宽到 1 秒，在计分时要求 63 毫秒以内。1,532 条使用了回答，3 条不符合条件，1 条超时。
- [使用实际超时机制](Benchmarks/engine-v19-qwen-timed-development.tsv)给接口 60 毫秒，只有超时或失败后才额外等待 155 毫秒再提交下一例。相同的 1,536 条中也有 1,532 条使用了回答。两种方法前九命中都从 298 提升到 493。追加的陌生语境试验使用本协议，故障和超时均保留在分母中。

正式界面仍以独立展示定时器为准。无论上一条何时排空，正在输入的拼音不会排队等千问。
