<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/Icons/app-dark.png">
    <img src="Docs/Icons/app.png" width="88" height="88" alt="">
  </picture>
  <h1>keyboard</h1>
  <p>一款在 Mac 上离线运行的简体拼音输入法</p>
  <p>macOS 27 · Swift · InputMethodKit · SwiftUI</p>
  <p><a href="README.en.md">English</a> · <a href="Docs/Usage.md">按键与词库</a> · <a href="Docs/Development.md">构建与测试</a> · <a href="RELEASING.md">打包与发布</a> · <a href="THIRD_PARTY_NOTICES.md">数据来源</a></p>
</div>

## 安装和切换

1. [下载 DMG](https://github.com/Lakphy/keyboard/releases/latest)，打开后把 **keyboard** 拖到「应用程序」。使用 ZIP 时先解压。
2. 从「应用程序」打开 **keyboard**，点 **安装并启用**。助手会把简体拼音输入法添加到当前 macOS 账户，保留已有输入法。想先体验，可以点「独立试打」。
3. 点 **切换到 keyboard**，或从屏幕右上角的输入法菜单选择 keyboard。输入 `nihao`，按空格得到「你好」。以后用 **Control + 空格** 切回上次使用的输入法。

安装后可以退出助手并推出 DMG。菜单里找不到 keyboard 时，点助手的「打开键盘设置…」，在「文字输入 → 编辑…」点 ＋，选「简体中文 → keyboard」并添加。仍未出现时，注销 Mac 账户后重新登录。[更新、移除与英文说明](Packaging/Install.txt)

以上流程适用于 0.14.0 起的版本。需要 macOS 27 和 Apple Silicon。请在下载页核对签名和公证状态，macOS 可能拦截未公证的测试包。

<p align="center">
  <img src="Docs/Glass/highlight.png" width="49%" alt="浅色候选窗，输入 shi，按词频查看候选字和表情">
  <img src="Docs/Glass/highlight-dark.png" width="49%" alt="深色候选窗，输入 nihao，第一项为你好">
</p>

**keyboard** 把拼音、英文补全和自定义短语放在同一个候选窗里。输入 `hel` 时，按 **2** 选「荷兰」，按 **4** 补全 `hello`。继续打完 `hello`，空格直接确认英文。打 `women` 时，空格仍然得到「我们」。

<p align="center">
  <img src="Docs/English/mixed.png" width="49%" alt="hel 的前三项是合理、荷兰、河流，第四项为 hello">
  <img src="Docs/English/mixed-english.png" width="49%" alt="输入 hello 后英文升到第一项">
</p>

## 输入与选词

- **拼音**　支持全拼、简拼、混拼和整句输入。按 ← 缩短待选范围，可以先选一部分，再继续修改剩下的拼音。
- **渐进补全**　上屏「我想去」后，输入 `bej` 可选「北京」。上屏「学习」后，输入 `js` 可在常规候选后看到「计算机」，未输入的部分用浅色显示。[增量解码、简拼排序和独立评测](Docs/Engine-v10.md)
- **整句混拼**　前面几个字还没上屏时，词尾的首字母也能利用它们选词。例如 `shurufack` 可选「输入法词库」，`xiangqush` 可选「想去上海」。[引擎设计](Docs/Engine-v6.md) · [混拼消歧](Docs/Engine-v7.md) · [首字母、漏键纠错与续词盲测](Docs/Engine-v8.md)
- **自动纠错**　输入 `diama` 后按空格得到「代码」，直接回车保留原拼写。可在输入设置中关闭。[纠错原理与评测](Docs/Correction.md)
- **上下文与续词**　上屏「想去」「桌面」「修改」后输入 `bj`，首选分别为「北京」「背景」「编辑」。上屏「我想」后输入 `he`，候选会优先考虑「喝」。也可以直接点按续词，或按 Tab 后用数字选词。连续输入会自动跳过续词条。[算法与实测](Docs/Association-v5.md)
- **中英混排**　小写输入根据拼音匹配程度安排英文位置。用 Shift 加字母可直接进入英文补全，确认后自动回到拼音。[查看混排规则和实测](Docs/English/mixed.md)
- **候选窗**　按 ↓ 展开，按 Tab 切换词频、部首、笔画、Emoji 和拆字。Liquid Glass 高亮跟随选词移动，连续打字时直接更新。支持向上展开、减少动态效果和降低透明度。
- **Emoji 联想**　输入 `shengrikuaile`，按 1 选「生日快乐」，按 2 选 🎂，按 3 选 🎉。上屏中文后也会按语境提示表情。按 ↓ 展开后点 **Emoji**，可以继续输入拼音或英文名搜索，向下滚动浏览全部 3,972 项，悬停查看中文名。[词库与排序](Docs/Emoji.md)
- **个人词库**　从「keyboard 设置… → 用户词库」添加常用词、姓名和短语，或导入带拼音的 TSV、Rime 词条。[词表示例](Examples/phrases.tsv)
- **候选词管理**　右键点按中文候选或联想词，选择「降低优先级」让它往后排，仍可选中。选择「彻底删除此词」并确认，会清除同名学习记录和用户词条，屏蔽该词。[降权、删除和恢复](Docs/Usage.md#调整或删除候选词)

## 隐私

拼音转换、联想和英文补全在本机完成。当前输入会话临时保留最近上屏的最多 48 个汉字，移动光标或离开输入框即清除。输入服务不联网查词，不读取剪贴板，也不安装全局按键监听器。

**没有保存过偏好时，学习、联想和诊断默认全部开启。** 安装前可点「调整选项…」。已保存的选择会保留。切换到 keyboard 后，点输入法菜单中的「keyboard 设置…」可逐项修改。旧用户也可以在「输入」页点「全部开启…」。

从 0.16.0 开始，安装包已包含 [Qwen3-0.6B-Base 量化模型](Docs/Qwen-v21.md)。切换到 keyboard 后即可打字，千问默认在后台预热，无需联网、下载组件或填写密钥。就绪后，千问根据最近上屏的最多 48 个汉字辅助全拼、简拼、同音词、纠错和续词首选。按键只用已经返回的分数。[使用方法](Docs/Usage.md#本机千问增强) · [对照测试](Docs/Qwen-v20.md)

[v26 个人学习](Docs/Personal-v26.md)会记录确认过的拼写和搭配，原位置立即退格可撤回本次学习。跨会话偏好、增强学习、按应用场景学习可以在「输入 → 个性化」中分别关闭。

个人数据只保存在这台 Mac 上，包含明文选词、拼音和加盐的前文摘要。关闭总开关会暂停使用并保留记录。「清除学习记录」会保留手动词条。[查看文件清单与删除方式](Docs/Usage.md#用户词库)

「keyboard 设置… → 诊断」默认在本机保留 14 天的数字统计。非首选中文样例也默认开启，以明文保留最近 7 天最多 100 对短词。关闭样例即清除，统计导出不含样例。[查看诊断范围和指标](Docs/Diagnostics.md)

## 项目状态

当前版本见[更新日志](CHANGELOG.md)，目标系统为 **macOS 27**。已在 Apple Silicon 上验证。仓库包括 Swift 源码、离线词表、[分层应用图标](Packaging/keyboard.icon)和回归测试。[Actions](https://github.com/Lakphy/keyboard/actions/workflows/package.yml) 提供临时签名测试包。正式版本的签名和公证状态以[发布说明](https://github.com/Lakphy/keyboard/releases)为准。

[构建与测试](Docs/Development.md) 说明如何预览、验证、安装和移除输入源。预览无需注册系统输入源。项目仍在开发中，暂未提供双拼和竖排候选。

## 权利说明

© Lakphy。项目原创代码、设计和文档公开供查阅，保留所有权利，未授予开源许可。GitHub 平台上的查看和 Fork 遵循 [GitHub 服务条款](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service)。除适用法律、平台条款或另行授权允许的范围外，未授权复制、修改或再分发。

第三方模型、推理库、词库和字符数据各自适用其原有许可，详见[第三方声明](THIRD_PARTY_NOTICES.md)。
