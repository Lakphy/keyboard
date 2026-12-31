# 打包与发布 keyboard

本项目面向 macOS 27 和 Apple Silicon。普通提交生成测试包，正式版本先进入 GitHub 草稿。两个流程都不会在构建机上安装或启用输入源。

| 流程 | 触发方式 | 结果 |
| --- | --- | --- |
| [Package](https://github.com/Lakphy/keyboard/actions/workflows/package.yml) | 推送到 `main` 或手动运行 | Actions 中的 `keyboard-macos-arm64.zip`，临时签名 |
| [Release](https://github.com/Lakphy/keyboard/actions/workflows/release.yml) | 从 `main` 手动运行，或推送 `v*` 标签 | 生成 [Release 草稿](https://github.com/Lakphy/keyboard/releases)，附 DMG、ZIP 和校验和 |

## 发布一个版本

1. 在 [Packaging/Info.plist](Packaging/Info.plist) 修改三段式 `CFBundleShortVersionString`，同时递增正整数 `CFBundleVersion`。
2. 在 [CHANGELOG.md](CHANGELOG.md) 顶部新增形如 `## [0.9.3] - 2027-01-01` 的小节。正文将作为发布说明，下载要求与实际签名状态由构建脚本追加。
3. 提交至 `main`。确认 **Package** 成功后，在 **Actions → Release → Run workflow** 选择 `main`。也可推送与当前版本精确匹配的标签。用 `python3 Scripts/version.py` 可检查版本和日志。
4. 在 **Releases** 里打开草稿，检查版本、签名状态、安装说明和下载内容。确认后由维护者手动点击 **Publish release**。手动运行时如果还没有标签，GitHub 在发布草稿时才为构建提交创建标签。

同版本已发布时流水线跳过，不会覆盖公开附件。已有草稿会更新到当前构建。同名标签指向另一提交、标签与应用版本不符、日志缺失、资产损坏或 GitHub 查询失败时停止。不要在流水线仍在上传时手动发布草稿。

## 本地验证

在[开发环境](Docs/Development.md)中首次构建或清理缓存后，先用 `make qwen-assets` 获取并校验约 427 MB 的公开组件。已有[私有离线归档](OfflineData/README.md)时，可改用 `python3 -B Tools/Offline/archive.py stage --group qwen`。随后运行以下任一打包目标。

```sh
make package
make release
```

两个目标都会执行 `make verify`。本地命令将分发包写入 `dist/`，不会创建 GitHub Release。已有本次验证通过的构建时，可以用 `Scripts/release.sh --skip-build --adhoc` 重新打测试包。源码或资源变化后应重新构建。

以 0.16.0 为例，Release 产物如下。

| 文件 | 用途 |
| --- | --- |
| `keyboard-0.16.0-arm64.dmg` | 可挂载的压缩磁盘映像 |
| `keyboard-0.16.0-arm64.zip` | 同一份应用的 ZIP 包 |
| `SHA256SUMS.txt` | 两个下载文件的 SHA-256 |
| `keyboard-0.16.0.md` | 发布正文，保存在 Actions 中并写入草稿 |

在下载目录同时放入 DMG、ZIP 和校验文件，执行 `shasum -a 256 -c SHA256SUMS.txt`。两种归档都包含 `keyboard.app` 和[中英安装说明](Packaging/Install.txt)。0.14.0 起，DMG 还包含「应用程序」快捷方式和访达布局，安装说明在镜像中隐藏。将 keyboard 拖到「应用程序」后打开，点「安装并启用」。只有内嵌的输入法会被复制到 `~/Library/Input Methods/keyboard.app`。

0.16.0 起，内嵌输入法同时携带千问权重、评分程序和动态库。安装后无需下载模型或设置 API 密钥。运行 [离线新装测试](Docs/Qwen-v21.md#如何复测) 可在隔离目录验证两种产物、模型损坏回退和实际评分。发布前还应在没有旧版组件的干净账户上验证 macOS 首次打开和系统输入源切换。

## 签名与公证

没有 Apple 凭据时，Release 会生成临时签名的测试构建。macOS 可能阻止运行，草稿会明确标注签名状态。配置 Developer ID 签名后可再启用公证。部分填写或凭据无效时流程报错，避免意外发布临时签名包。

在 GitHub 的 **Settings → Secrets and variables → Actions** 中按需设置仓库 Secrets。只在 macOS 打包步骤中使用，勿写入代码、提交或 Issue。

| 名称 | 内容 |
| --- | --- |
| `KEYBOARD_SIGNING_IDENTITY` | Developer ID Application 证书标识，也可用 `APPLE_SIGNING_IDENTITY` |
| `APPLE_CERTIFICATE` | 包含私钥的 PKCS#12 证书文件，经 Base64 编码 |
| `APPLE_CERTIFICATE_PASSWORD` | 导出证书的密码 |
| `APPLE_ID`、`APPLE_APP_SPECIFIC_PASSWORD`、`APPLE_TEAM_ID` | Apple 公证账号、App 专用密码和团队 ID，三项一起配置 |

本机已有 Developer ID 证书时，通过环境变量 `KEYBOARD_SIGNING_IDENTITY` 指定它。可选的 `KEYBOARD_NOTARY_PROFILE` 指向已有的 `notarytool` 钥匙串凭据。可用 `Scripts/release.sh --adhoc` 强制临时签名，或用 `--skip-notarize` 保留签名并跳过公证。

## 验证范围

两个 macOS 任务在使用签名凭据前执行[组件准备](.github/actions/prepare-qwen/action.yml)。缓存只包含公开模型、库归档和头文件，按运行器系统、架构和准备脚本摘要区分。命中缓存仍逐件核对 SHA-256，缺失或损坏时重新下载并校验。[构建脚本](Scripts/ci-build.sh)优先选择 Xcode 27.3，重新编译评分程序，并通过 `make verify` 检查包内模型能否对候选词打分。

使用 Developer ID 时，[发布脚本](Scripts/release.sh)先签动态库和评分程序，随后[更新签名后文件的摘要清单](Scripts/qwen_bundle.py)，依次签内嵌输入法和外层助手，并再次校验。启用公证时先为应用提交公证并附加凭据，再制作两个包，单独对 DMG 签名、公证和附加凭据。

[归档脚本](Scripts/archive.sh)会解压 ZIP、只读挂载 DMG，逐文件比对应用与安装说明，验证助手与内嵌输入法的代码签名，并检查镜像背景、访达布局和指向 `/Applications` 的链接。背景和布局保存在 [Packaging/DMG](Packaging/DMG)，常规打包无需运行生成脚本。

[Package](.github/workflows/package.yml) 与 [Release](.github/workflows/release.yml) 默认只读。只有最后的 Linux 草稿任务有仓库内容写权限。它重新核对标签、已发布状态和校验和，不接触 Apple 证书。
