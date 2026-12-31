<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/Icons/app-dark.png">
    <img src="Docs/Icons/app.png" width="88" height="88" alt="">
  </picture>
  <h1>keyboard</h1>
  <p>An offline Pinyin input method for Simplified Chinese on macOS 27</p>
  <p><a href="README.md">简体中文</a> · <a href="Docs/Development.md">Build notes (中文)</a> · <a href="THIRD_PARTY_NOTICES.md">Third-party notices</a></p>
</div>

## Install and switch

1. [Download the DMG](https://github.com/Lakphy/keyboard/releases/latest) and drag **keyboard** into **Applications**. For the ZIP, extract it first.
2. Open keyboard from Applications and click **安装并启用** to install and enable it for your account. **独立试打** opens an isolated preview.
3. Click **切换到 keyboard** or select keyboard in the menu bar input menu. Type `nihao` and press Space for 你好. Control-Space returns to your previous input source.

You can now quit the assistant and eject the disk image. If keyboard is missing, open System Settings → Keyboard → Text Input → Edit, click + and add keyboard under Chinese, Simplified. Log out and back in if needed. These instructions apply to 0.14.0 and later on Apple Silicon running macOS 27 or later. [Update and removal](Packaging/Install.txt)

<p align="center">
  <img src="Docs/Glass/highlight.png" width="49%" alt="Light appearance with candidates for shi">
  <img src="Docs/Glass/highlight-dark.png" width="49%" alt="Dark appearance with candidates for nihao">
</p>

**keyboard** combines Pinyin, English completions and personal phrases in one candidate panel. Type `hel` and press **2** for 荷兰 or **4** for `hello`. Finish typing `hello` and the English word moves to the first position. For `women`, the first choice stays 我们.

## Typing

Offline Pinyin correction is on by default. Type `diama` and press Space for 代码, or press Return to keep `diama`. You can disable correction in the Input settings.

You can mix full syllables and initials in one composition. For example, `shurufack` suggests 输入法词库. With learning enabled, keyboard stores up to four confirmed choices per spelling in plain text on this Mac and ranks them by frequency and recency. [Engine design](Docs/Engine-v6.md) · [Mixed Pinyin](Docs/Engine-v7.md) · [Initials, missing keys and next-word evaluation](Docs/Engine-v8.md) (in Chinese)

After committing 我想去, try `bej` for 北京. After 学习, typing `js` can also suggest 计算机, with the extra character shown in a lighter color. With learning enabled, pressing Backspace immediately at the same insertion point withdraws that confirmation from learning. [Incremental decoding, ranking and independent benchmarks](Docs/Engine-v10.md) (in Chinese)

Right-click a Chinese candidate or next-word suggestion to lower its priority (降低优先级) or restore it (恢复优先级). Lowering keeps the word selectable. Confirming 彻底删除此词 removes matching learning records, user phrases and diagnostic examples, and blocks the exact word across spellings and predictions. You can add it back manually in 用户词库. [Candidate controls](Docs/Usage.md#调整或删除候选词) (in Chinese)

| Key | Action |
| --- | --- |
| Space or 1–9 | Confirm the highlighted candidate or select by position in the current row |
| Return | Commit the original spelling, or confirm the highlight after navigating |
| Shift + letter | Start a single English word, then return to Pinyin after confirmation |
| ↓ then Tab | Expand the panel and cycle through frequency, radicals, stroke count, emoji and character components |
| Esc | Cancel the current composition |

Type `shengrikuaile` to choose 生日快乐, 🎂 or 🎉 with 1, 2 or 3. Emoji can also appear after committed Chinese text. Expand with ↓ and select **Emoji** to keep searching by Pinyin or English name. Scroll through all 3,972 entries in Unicode Emoji 18.0, including multi-code-point sequences. [Offline ranking and coverage (中文)](Docs/Emoji.md)

Type one initial per syllable after a Chinese phrase. For example, `bj` can suggest 北京 after 想去 and 背景 after 桌面. After committing Chinese text, click a suggestion or press Tab to enter the suggestion row. Space, Return and number keys keep their usual behavior until you enter that row. The “上屏后显示联想词” setting hides the row without disabling contextual ranking. See [independent prediction benchmarks and replay protocol (中文)](Docs/Association-v5.md).

## Local data and settings

With no saved preferences, learning, predictions, local Qwen and diagnostics are on by default. Click **调整选项…** before installing to customize them. Existing settings are preserved. After switching to keyboard, open **keyboard 设置…** in the input menu. Use **全部开启…** on the input tab to enable these features together.

Starting with 0.16.0, the installer includes [Qwen3-0.6B-Base](Docs/Qwen-v21.md) and its local inference runtime. Qwen warms up in the background when you switch to keyboard. You can type immediately, even offline. A local helper receives up to 48 recently committed Chinese characters and multi-character suggestions over a private pipe. Its [scores](Docs/Qwen-v20.md) help rank full Pinyin, initials, homophones, single-key repairs and next words. Keystrokes never wait for inference. No model is downloaded automatically.

[Personalization](Docs/Personal-v26.md) learns spellings, sequences and spelling repairs. Selected words and Pinyin are stored in plain text on this Mac, alongside salted context digests. [Cross-session preferences](Docs/Usage.md#个性化续词) use salted word digests and topic vectors. Scenario learning stores category-specific preferences without app identifiers. Clearing learning keeps manually added phrases. Files are stored under `~/Library/Application Support/keyboard/`.

[Local diagnostics](Docs/Diagnostics.md) keep 14 days of aggregate counts and timings and up to 100 pairs of short Chinese words in plain text for seven days when you choose an alternative. Turning off examples deletes them. Exports exclude examples. No diagnostic data is uploaded.

## Development status

The [current version](CHANGELOG.md) targets macOS 27. The app uses Swift, InputMethodKit, AppKit and SwiftUI. The repository includes the lexicons. For a source build, run `make qwen-assets` once or restore the offline assets before building. `make verify` runs the Swift tests, an isolated app check and candidate ranking regressions. It requires a logged-in Mac with Xcode 27 and Python 3. The [Package workflow](https://github.com/Lakphy/keyboard/actions/workflows/package.yml) produces ad hoc test builds. Check the [release notes](https://github.com/Lakphy/keyboard/releases) for signing and notarization status. See [packaging instructions](RELEASING.md) for details.

## Rights

© Lakphy. All rights reserved. The original source, design and documentation are public for inspection. No open-source license is granted. Viewing and forking on GitHub are subject to the [GitHub Terms of Service](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service). No permission to reproduce, modify or redistribute is granted beyond applicable law, platform terms or separate authorization.

Third-party data retains its own licenses. See [third-party notices](THIRD_PARTY_NOTICES.md).
