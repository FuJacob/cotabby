<p align="center">
  <a href="https://cotabby.app">
    <img height="150" alt="Cotabby logo" src=".github/assets/readme/logo.png" />
  </a>
</p>

<h1 align="center">Cotabby [beta]</h1>

<p align="center"><em>Open-source, local-first AI autocomplete for macOS.</em></p>

<p align="center">
  <a href="https://cotabby.app"><img width="200" alt="Visit landing page" src="https://github.com/user-attachments/assets/c28fbb4b-6dfb-4403-a040-1df61daf4df2" /></a>
  <a href="https://github.com/FuJacob/cotabby/releases/latest/download/Cotabby.dmg"><img width="200" alt="Download for macOS" src="https://github.com/user-attachments/assets/d5cb4454-d2ab-41d3-9d36-171d44ebfc52" /></a>
  <a href="https://ko-fi.com/cotabby"><img width="200" alt="Support Cotabby" src=".github/assets/readme/support-cotabby.png" /></a>
</p>

<p align="center">
  <a href="https://github.com/FuJacob/cotabby/actions/workflows/build.yml"><img alt="Build" src="https://img.shields.io/github/actions/workflow/status/FuJacob/cotabby/build.yml?branch=main" /></a>
  <a href="https://github.com/FuJacob/cotabby/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/FuJacob/cotabby" /></a>
  <a href="https://github.com/FuJacob/cotabby/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/FuJacob/cotabby/total" /></a>
  <a href="LICENSE"><img alt="License: AGPL v3" src="https://img.shields.io/badge/license-AGPL--3.0-blue.svg" /></a>
</p>

---

Cotabby adds AI autocomplete to almost any text field on your Mac. Suggestions appear in gray next to your cursor as you type. Press `Tab` to accept the next word, or keep typing to ignore it.

By default, suggestions are generated on your Mac. There's no account and no telemetry. Cotabby is free, and you can [support it on Ko-fi](https://ko-fi.com/cotabby).

## Demo

<table align="center">
  <tr>
    <td align="center"><img src="gifs/slack.gif" alt="Accepting gray autocomplete suggestions while writing a Slack message" width="400" /><br /><sub>Autocomplete</sub></td>
    <td align="center"><img src="gifs/imessage.gif" alt="Typing a colon and a name to insert an emoji in iMessage" width="400" /><br /><sub>Emoji</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="gifs/autocorrect.gif" alt="Correcting a typo while writing an email" width="400" /><br /><sub>Typo correction</sub></td>
    <td align="center"><img src="gifs/macros.gif" alt="Typing a slash command to insert a date in an email" width="400" /><br /><sub>Macros</sub></td>
  </tr>
</table>

<p align="center"><a href="https://www.youtube.com/watch?v=p3TIgxQFQGE">Watch the full demo on YouTube</a></p>

## Install

Cotabby requires macOS 14 or later.

### Homebrew

```sh
brew tap FuJacob/cotabby
brew trust --cask fujacob/cotabby/cotabby
brew install --cask cotabby
```

Homebrew 6 requires you to [trust third-party casks](https://docs.brew.sh/Tap-Trust). The second line trusts only Cotabby, not the whole [tap](https://github.com/FuJacob/homebrew-cotabby). Skip it if your version of Homebrew doesn't have `brew trust`.

To upgrade later, run `brew upgrade --cask cotabby`.

### Manual download

[Download the latest release](https://github.com/FuJacob/cotabby/releases/latest/download/Cotabby.dmg), open it, and drag Cotabby into your Applications folder.

## Usage

When a suggestion appears:

| Key              | Action                      |
| ---------------- | --------------------------- |
| `Tab`            | Accept the next word        |
| `` ` `` (backtick) | Accept the whole suggestion |
| `Esc`            | Dismiss the suggestion      |

In Settings, you can change both accept keys or have `Tab` accept a phrase at a time.

Cotabby can also:

- **Insert emoji:** type `:rocket:`.
- **Run macros:** type `/` for dates, quick math, unit and currency conversion, and random values. For example, `/today` gives you today's date.
- **Fix typos:** press `Tab` to accept a correction.
- **Match how you write:** add your name, languages, and writing style in Settings.

You can also choose whether Cotabby predicts ahead, completes words, and shows the words that follow. It stays off in most terminal apps, including Terminal and iTerm2.

## Engines

Cotabby can generate suggestions in three ways, and you can switch at any time:

- **Apple Intelligence** uses the model built into macOS 26 or later, on Macs that support it. There's nothing to download.
- **Open Source** runs a model you download, entirely on your Mac.
- **Endpoint** connects to an OpenAI-compatible server: Ollama on your Mac, a computer on your network, or a hosted service over HTTPS. API keys are stored in Keychain.

If your Mac supports Apple Intelligence, start there. Otherwise, choose Open Source and download a model in Settings:

| Model          | Based on                                                                                      | Size    | Best for                     |
| -------------- | --------------------------------------------------------------------------------------------- | ------- | ---------------------------- |
| `tabby-2-nano` | [Qwen3.5 0.8B, Q6_K](https://huggingface.co/mradermacher/Qwen3.5-0.8B-Base-i1-GGUF)           | ~0.8 GB | Speed, or Macs with less memory |
| `tabby-2-mini` | [Qwen3.5 2B, Q4_K_M](https://huggingface.co/mradermacher/Qwen3.5-2B-Base-i1-GGUF)             | ~1.4 GB | Everyday use                 |
| `tabby-2-base` | [Gemma 4 E2B, Q6_K](https://huggingface.co/mradermacher/gemma-4-E2B-i1-GGUF)                  | ~4.5 GB | Better suggestions           |
| `tabby-2-pro`  | [Gemma 4 E4B, Q4_K_M](https://huggingface.co/mradermacher/gemma-4-E4B-i1-GGUF)                | ~5.0 GB | The best suggestions         |

<details>
<summary><strong>Use your own model</strong></summary>

<br />

The Open Source engine runs GGUF models with [llama.cpp](https://github.com/ggerganov/llama.cpp), through [CotabbyInference](https://github.com/FuJacob/cotabbyinference). It's built for *base* models, which continue your text, rather than chat models, which reply to it.

To add a model, put its `.gguf` file in Cotabby's models folder, then open the Cotabby menu. [Unsloth](https://huggingface.co/unsloth) has many to choose from. Larger models write better but run slower and use more memory. Smaller quantizations, such as `Q3_K_M` and `Q4_K_S`, save space but lower the quality.

</details>

## Privacy

- **Your text stays on your Mac** with the Apple Intelligence and Open Source engines. Endpoint sends a limited amount of it, plus any context you've turned on, to the server you set up.
- **There are no analytics, telemetry, or crash reports.** Apart from Endpoint, Cotabby only goes online to find and download models and check for updates.
- **What you type isn't saved to disk by default.** If you turn on Typing History, Cotabby keeps an encrypted record on your Mac and never sends it to an endpoint. If you turn on automatic typo fixing, it remembers words you change back.
- **Password fields are off limits.** Cotabby never generates, shows, or inserts suggestions in password and other secure fields.

## Permissions

Cotabby works inside other apps, so it needs your permission. It walks you through this the first time you open it.

- **Accessibility** lets Cotabby read the text field you're typing in, notice when you type or press an accept key, and insert the text you accept.
- **Screen Recording** (optional) lets Cotabby use what's around your cursor as context, and match the app's font, size, and position when the app doesn't report them. Everything else works without it.

> [!IMPORTANT]
> On macOS 27.3 and later, Accessibility is called **System & App Protection Override**. When you add Cotabby there, choose **Override System Protections**. If you pick **Choose Apps**, macOS doesn't let Cotabby see your typing, so suggestions never appear.

## Contributing

Contributions are welcome. You'll need Xcode with Command Line Tools and an Apple Development certificate. To get the certificate, add your Apple ID in Xcode under **Settings > Accounts** (a free account works) and let Xcode create one. Apple Silicon is strongly recommended for running local models.

```bash
git clone https://github.com/FuJacob/cotabby.git Cotabby
cd Cotabby
scripts/dev-setup.sh
scripts/prepare_cotabby_workspace.sh
open build/cotabby-dependencies/Cotabby.xcworkspace
```

`dev-setup.sh` sets up code signing with your certificate and only needs to run once. Skip it if you're on Cotabby's development team. In Xcode, build the **Cotabby Dev** scheme. Packages are pinned to the versions that CI and releases use.

Before you open a pull request, read [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md). [ARCHITECTURE.md](ARCHITECTURE.md) explains how Cotabby works inside.

## Maintainers

Cotabby was created by [@FuJacob](https://github.com/FuJacob), who maintains it today.

Previous maintainers: [@akramj13](https://github.com/akramj13) and [@jam-cai](https://github.com/jam-cai).

## Acknowledgments

Cotabby is built with:

- [llama.cpp](https://github.com/ggerganov/llama.cpp) and [CotabbyInference](https://github.com/FuJacob/cotabbyinference) for running local models
- Apple's FoundationModels, Accessibility, SwiftUI, and AppKit
- [Sparkle](https://github.com/sparkle-project/Sparkle) for updates, [swift-log](https://github.com/apple/swift-log) for logging, and [LaunchAtLogin](https://github.com/sindresorhus/LaunchAtLogin-Modern) for opening at login
- [GitHub gemoji](https://github.com/github/gemoji) for emoji data, and Hugging Face for hosting models
- [SymSpell](https://github.com/wolfgarbe/SymSpell) by Wolf Garbe (MIT) for multilingual typo correction, with word frequencies derived from [Google Ngrams](https://books.google.com/ngrams) (CC BY 3.0) and licensed SCOWL/Hunspell word lists

Thank you to everyone who has filed issues, tested prereleases, and sent pull requests.

## License

Cotabby is licensed under the [GNU Affero General Public License v3.0](LICENSE). You can use, study, modify, and share it. If you distribute a modified version, or let people use one over a network, you must provide its source code under the same license.

Dependencies, emoji data, and downloadable models have their own licenses and terms. Notices for SymSpell and the bundled word lists are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
