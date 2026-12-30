<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/Icons/app-dark.png">
    <img src="Docs/Icons/app.png" width="88" height="88" alt="">
  </picture>
  <h1>keyboard</h1>
  <p>An offline Pinyin input method for Simplified Chinese on macOS 27</p>
  <p><a href="README.md">简体中文</a> · <a href="Docs/Development.md">Build notes (中文)</a> · <a href="THIRD_PARTY_NOTICES.md">Third-party notices</a></p>
</div>

<p align="center">
  <img src="Docs/Glass/highlight.png" width="49%" alt="Light appearance with candidates for shi">
  <img src="Docs/Glass/highlight-dark.png" width="49%" alt="Dark appearance with candidates for nihao">
</p>

**keyboard** combines Pinyin, English completions and personal phrases in one candidate panel. Type `hel` and press **2** for 荷兰 or **4** for `hello`. Finish typing `hello` and the English word moves to the first position. For `women`, the first choice stays 我们.

## Typing

Offline Pinyin correction is on by default. Type `diama` and press Space for 代码, or press Return to keep `diama`. You can disable correction in the Input settings.

You can mix full syllables and initials in one composition. For example, `shurufack` suggests 输入法词库. With learning enabled, keyboard stores up to four confirmed choices per spelling in plain text on this Mac and ranks them by frequency and recency. [Engine design](Docs/Engine-v6.md) · [Mixed Pinyin](Docs/Engine-v7.md) · [Initials, missing keys and next-word evaluation](Docs/Engine-v8.md) (in Chinese)

After committing 我想去, try `bej` for 北京. After 学习, typing `js` can also suggest 计算机, with the extra character shown in a lighter color. With learning enabled, pressing Backspace immediately at the same insertion point withdraws that confirmation from learning. [Incremental decoding, ranking and independent benchmarks](Docs/Engine-v10.md) (in Chinese)

| Key | Action |
| --- | --- |
| Space or 1–9 | Confirm the highlighted candidate or select by position in the current row |
| Return | Commit the original spelling, or confirm the highlight after navigating |
| Shift + letter | Start a single English word, then return to Pinyin after confirmation |
| ↓ then Tab | Expand the panel and cycle through frequency, radicals, stroke count, emoji and character components |
| Esc | Cancel the current composition |

Type `shengrikuaile` to choose 生日快乐, 🎂 or 🎉 with 1, 2 or 3. Emoji can also appear after committed Chinese text. Expand with ↓ and select **Emoji** to keep searching by Pinyin or English name. Scroll through all 3,972 entries in Unicode Emoji 18.0, including multi-code-point sequences. [Offline ranking and coverage (中文)](Docs/Emoji.md)

Type one initial per syllable after a Chinese phrase. For example, `bj` can suggest 北京 after 想去 and 背景 after 桌面. After committing Chinese text, click a suggestion or press Tab to enter the suggestion row. Space, Return and number keys keep their usual behavior until you enter that row. The “上屏后显示联想词” setting hides the row without disabling contextual ranking. See [independent prediction benchmarks and replay protocol (中文)](Docs/Association-v5.md).

[Engine v19](Docs/Engine-v19.md) uses a compact context model for initials and retrieves whole words after a pause. [Local Qwen](Docs/Qwen-v19.md) is a separate, optional component. When enabled, a local helper receives up to 48 recently committed Chinese characters and multi-character suggestions over a private pipe. This option is off by default. The input method runs locally. The session keeps up to 48 recently committed Chinese characters in memory and clears them on cursor movement or loss of focus. Learning is off by default. When enabled, up to 256 contextual preference profiles live in memory and are discarded when learning is disabled, its records are cleared, or the process exits. With learning enabled, the app stores salted digests of short contexts and the selected continuation words in plain text. An additional [opt-in setting](Docs/Usage.md#个性化续词) also uses existing continuation records to rank familiar words and stores salted word digests and compressed topic vectors across launches. These topic profiles expire after 30 days without confirmation and are pruned on use. Personal phrases and learned preferences are stored separately under `~/Library/Application Support/keyboard/`.

[v26 personalization](Docs/Personal-v26.md) adds two optional settings. Enhanced learning can discover repeated compounds, adapt to spelling repairs and learn word sequences. Its files include short words and new term spellings in plain text, along with salted context digests. Scenario learning adds category-specific scores on top of shared preferences. It does not save app identifiers. Both options default to off. Clearing learning keeps manually added phrases.

[Local diagnostics](Docs/Diagnostics.md) keep 14 days of aggregate counts and timings by default. You can disable them, export a numeric report or clear them in Settings. A separate, opt-in feature stores up to 100 pairs of short Chinese words in plain text for seven days when you choose an alternative. Turning it off deletes the examples. Exports exclude examples. No diagnostic data is uploaded.

## Development status

The [current version](CHANGELOG.md) targets macOS 27. The app uses Swift, InputMethodKit, AppKit and SwiftUI. The repository includes the lexicons used by normal builds. `make verify` runs the Swift tests, an isolated app check and candidate ranking regressions. It requires a logged-in Mac with Xcode 27 and Python 3. The [Package workflow](https://github.com/Lakphy/keyboard/actions/workflows/package.yml) produces ad hoc test builds. Check the [release notes](https://github.com/Lakphy/keyboard/releases) for signing and notarization status. See [packaging instructions](RELEASING.md) for details.

## Rights

© Lakphy. All rights reserved. The original source, design and documentation are public for inspection. No open-source license is granted. Viewing and forking on GitHub are subject to the [GitHub Terms of Service](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service). No permission to reproduce, modify or redistribute is granted beyond applicable law, platform terms or separate authorization.

Third-party data retains its own licenses. See [third-party notices](THIRD_PARTY_NOTICES.md).
