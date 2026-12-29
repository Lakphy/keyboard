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

| Key | Action |
| --- | --- |
| Space or 1–9 | Confirm the highlighted candidate or select by position in the current row |
| Return | Commit the original spelling, or confirm the highlight after navigating |
| Shift + letter | Start a single English word, then return to Pinyin after confirmation |
| ↓ then Tab | Expand the panel and cycle through frequency, radicals, stroke count, emoji and character components |
| Esc | Cancel the current composition |

The input method runs locally. Learning is off by default. Personal phrases and learned preferences are stored separately under `~/Library/Application Support/keyboard/`.

## Development status

The [current version](CHANGELOG.md) targets macOS 27. The app uses Swift, InputMethodKit, AppKit and SwiftUI. The repository includes the lexicons used by normal builds. `make verify` runs the Swift tests, an isolated app check and candidate ranking regressions. It requires a logged-in Mac with Xcode 27 and Python 3. The [Package workflow](https://github.com/Lakphy/keyboard/actions/workflows/package.yml) produces ad hoc test builds. Check the [release notes](https://github.com/Lakphy/keyboard/releases) for signing and notarization status. See [packaging instructions](RELEASING.md) for details.

## Rights

© Lakphy. All rights reserved. The original source, design and documentation are public for inspection. No open-source license is granted. Viewing and forking on GitHub are subject to the [GitHub Terms of Service](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service). No permission to reproduce, modify or redistribute is granted beyond applicable law, platform terms or separate authorization.

Third-party data retains its own licenses. See [third-party notices](THIRD_PARTY_NOTICES.md).
