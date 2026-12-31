# 离线训练环境

普通应用构建直接使用项目里的词库和模型。下面的环境用于在 Apple Silicon 上重建训练输入、导出模型和回放评测。需要 macOS 和本机的 Xcode 工具链。归档中的二进制依赖针对标准版 CPython 3.13（arm64，启用 GIL），实测版本为 3.13.3。

## 还原和安装

从项目根目录运行。归档中的 Python 安装包需要先从私有快照还原，可用本机现有的 Python 3.9 以上版本执行还原脚本。

```sh
python3 -B Tools/Offline/archive.py restore --group environment
d=OfflineData/files/environment
pkgutil --check-signature "$d/python-3.13.3-macos11.pkg"
```

如果缺少合适的解释器，归档附有 [Python 3.13.3 官方 macOS universal2 安装包](https://www.python.org/downloads/release/python-3133/)和对应的 Sigstore 文件。已核对 Python Software Foundation 的安装包签名、公证状态及 SHA-256（`1d0beccb31e20561db2acf223dce2b0572bb1929abe46cfe931f0fe53a6c5f6a`）。安装包只供复现历史环境，下面的脚本不会运行它。默认调用 `python3.13`，也可用 `PYTHON` 指定标准解释器的路径。

```sh
Tools/Offline/run.sh Tools/Offline/environment.sh train
Tools/Offline/run.sh Tools/Offline/environment.sh expert
```

两套虚拟环境各需一个新目录。可在环境名后指定其他目标目录。脚本从本地 wheel 目录安装，关闭在线索引和 pip 缓存，核对每个依赖的 SHA-256，最后执行 `pip check` 和导入测试。原始 PyPI 文件地址和哈希保存在归档的 `environment/wheels.tsv` 中。两套环境共需约 1.2 GiB 工作空间，独立于训练数据。

| 环境 | 用途 | 锁定清单 |
|---|---|---|
| `build/offline-env/train` | 词库和语料、Core ML 导出、PyTorch 训练与复测。NumPy 2.6.0、PyTorch 2.16.0、coremltools 9.0、PyArrow 20.0.0 | [22 项依赖](environment.train.txt) |
| `build/offline-env/expert` | MSIME 教师投影和蒸馏。NumPy 2.2.5、ONNX Runtime 1.21.1 | [9 项依赖](environment.expert.txt) |

用目标环境的解释器运行对应命令。脚本若直接调用 `python3`，可先执行 `. build/offline-env/train/bin/activate`，完成后执行 `deactivate`。示例使用仓库中的成品权重，不修改模型。

```sh
Tools/Offline/run.sh build/offline-env/train/bin/python -B \
    Tools/Language/Memory19/reference.py Data/Language/memory.kbm
```

coremltools 9.0 导入时会提示 PyTorch 2.16.0 未经官方测试。该搭配沿用[上下文模型的原始环境](../Language/Context/README.md)。浮点重训可能受硬件和运算顺序影响。历史评测按各自的脚本解压校验过的 THULAC 和 pypinyin 文件，需同时还原评测组。

## 评测需要的 zstd

如果本机已有 `zstd`，可跳过本节。下列命令使用归档的 [Zstandard 1.5.7 源码发布包](https://github.com/facebook/zstd/releases/tag/v1.5.7)，在项目的临时构建目录中编译，只向当前 shell 的 PATH 添加可执行文件。原包内保留上游许可证。

```sh
d=OfflineData/files/environment
(cd "$d" && shasum -a 256 -c zstd-1.5.7.tar.gz.sha256)
mkdir -p build
scratch=$(mktemp -d "$PWD/build/zstd.XXXXXXXX")
tar -xzf "$d/zstd-1.5.7.tar.gz" -C "$scratch"
programs="$scratch/zstd-1.5.7/programs"
make -C "$programs" -j4 HAVE_ZLIB=0 HAVE_LZMA=0 HAVE_LZ4=0 zstd
export PATH="$programs:$PATH"
zstd --version
```
