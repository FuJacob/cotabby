# Cotabby · macOS 输入补全 / Text autocomplete

[中文](#chinese) · [English](#english)

<a name="chinese"></a>
## 中文

Cotabby 是 macOS 菜单栏里的文字补全工具。它在当前输入位置显示建议，也支持表情补全、拼写纠正和以 `/` 调用的计算、日期及单位换算。

### 这个分支改了什么

全局输入法候选框避让功能位于 [`fix/ime-candidate-window-overlap`](https://github.com/HUANGWennan/cotabby/tree/fix/ime-candidate-window-overlap)。预测浮窗出现后每隔 120 毫秒检查一次位置，尽量避开光标和候选框。浮窗隐藏后停止检查。该逻辑适用于所有应用，行内提示保持原样。窗口信息不完整或屏幕空间不足时，仍可能发生遮挡。

### 获取和构建

要使用上述改动，请安装 Xcode 及命令行工具，运行以下命令，然后在 Xcode 中选择 **Cotabby Dev** 方案。上游官网、Homebrew 和英文说明中的上游下载按钮提供原项目版本。

```sh
git clone --branch fix/ime-candidate-window-overlap https://github.com/HUANGWennan/cotabby.git Cotabby
cd Cotabby
scripts/prepare_cotabby_workspace.sh
open build/cotabby-dependencies/Cotabby.xcworkspace
```

如需单独检查浮窗定位，在功能分支根目录运行以下命令。

```sh
swiftc Cotabby/Support/Presentation/Geometry/PredictionCardPlacement.swift Checks/GlobalCheck.swift -o "$TMPDIR/cotabby-check"
"$TMPDIR/cotabby-check"
```

### 使用和权限

- macOS 14 及以上可使用开源模型。在菜单栏下载模型，或将兼容的 GGUF 文件加入模型目录后刷新。nano、mini、base、pro 的大小分别约为 0.8、1.4、4.5 和 5.0 GB。支持 Apple Intelligence 的 Mac 可在 macOS 26 及以上选用系统模型。
- 默认用 Tab 接受下一个词，用反引号接受整条建议，用 Esc 取消。可在设置中更改快捷键和接受方式。输入 `:rocket:` 可尝试表情补全。
- 辅助功能权限用于读取文本与光标位置、识别按键和插入已接受的建议。屏幕录制权限可选，用于视觉上下文和显示位置校准。密码等安全输入框中禁用补全。
- 系统模型和本地开源模型在本机生成建议。选择 OpenAI 兼容接口后，请求会发往你指定的地址，可能是本机、局域网或公网服务。接口凭据保存在钥匙串。下载模型和检查更新也会联网。

### 项目来源

原作者为 [FuJacob](https://github.com/FuJacob)。参阅[架构](ARCHITECTURE.md)、[贡献指南](CONTRIBUTING.md)、[行为准则](CODE_OF_CONDUCT.md)、[AGPL-3.0 许可证](LICENSE)和[第三方声明](THIRD_PARTY_LICENSES.md)。英文原文保留了演示、模型来源、维护者和致谢名单。

---

<a name="english"></a>
## English

### Global IME candidate avoidance

Build [`fix/ime-candidate-window-overlap`](https://github.com/HUANGWennan/cotabby/tree/fix/ime-candidate-window-overlap) to get the fork's placement changes. While a floating prediction is visible, Cotabby checks its position every 120 ms across apps and tries to keep it clear of the caret and IME candidate windows. Checks stop when the card hides. Inline suggestions are unchanged. Limited space or missing window metadata can still cause overlap.

Install Xcode and Command Line Tools, run the following commands and choose **Cotabby Dev** in Xcode. The upstream downloads, Homebrew instructions and development clone further down refer to the original project.

```sh
git clone --branch fix/ime-candidate-window-overlap https://github.com/HUANGWennan/cotabby.git Cotabby
cd Cotabby
scripts/prepare_cotabby_workspace.sh
open build/cotabby-dependencies/Cotabby.xcworkspace
```

Run the geometry checks from the feature branch root.

```sh
swiftc Cotabby/Support/Presentation/Geometry/PredictionCardPlacement.swift Checks/GlobalCheck.swift -o "$TMPDIR/cotabby-check"
"$TMPDIR/cotabby-check"
```

### Upstream documentation


<p align="center">
  <a href="https://cotabby.app" target="_blank">
    <img height="150" alt="Cotabby logo" src=".github/assets/readme/logo.png" />
  </a>
</p>

<h1 align="center">Cotabby [beta]</h1>

<p align="center"><em>Open-source, local-first AI autocomplete for macOS.</em></p>

<p align="center">
  <a href="https://cotabby.app">
  <img width="200" alt="landing-page" src="https://github.com/user-attachments/assets/c28fbb4b-6dfb-4403-a040-1df61daf4df2" /></a>


<a href="https://github.com/FuJacob/cotabby/releases/latest/download/Cotabby.dmg">
<img width="200" alt="download" src="https://github.com/user-attachments/assets/d5cb4454-d2ab-41d3-9d36-171d44ebfc52" /></a>


<a href="https://ko-fi.com/cotabby" target="_blank">
<img width="200" alt="support" src=".github/assets/readme/support-cotabby.png" />
</a></p>

<p align="center">
  <a href="https://github.com/FuJacob/cotabby/actions/workflows/build.yml"><img alt="Build" src="https://img.shields.io/github/actions/workflow/status/FuJacob/cotabby/build.yml?branch=main" /></a>
  <a href="LICENSE"><img alt="License: AGPL v3" src="https://img.shields.io/badge/license-AGPL--3.0-blue.svg" /></a>
  <a href="https://github.com/FuJacob/cotabby/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/FuJacob/cotabby" /></a>
  <a href="https://github.com/FuJacob/cotabby/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/FuJacob/cotabby/total" /></a>
  <a href="https://github.com/FuJacob/cotabby/stargazers"><img alt="Stars" src="https://img.shields.io/github/stars/FuJacob/cotabby?style=flat" /></a>
  <img alt="Swift" src="https://img.shields.io/badge/Swift-F05138?logo=swift&amp;logoColor=white" />
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey" />
</p>

<p align="center">
  <sub>Cotabby is free and open-source — maintained by two students. If it's useful to you, please consider supporting Cotabby's future.</sub>
</p>

---

## What It Does

Cotabby adds AI autocomplete to almost any text field on your Mac. As you type, a gray suggestion appears inline next to your cursor. Press `Tab` to accept it a word at a time, or keep typing to ignore it.

The default Apple Intelligence and Open Source engines run on your Mac. No account or telemetry is
required. An optional OpenAI-compatible engine can connect to a server you configure.

## Demo

<p align="center">
  <a href="https://www.youtube.com/watch?v=p3TIgxQFQGE"><strong>Watch on YouTube →</strong></a>
</p>

<div align="center">

|  |  |
|:---:|:---:|
| <img src="gifs/slack.gif" alt="Cotabby emoji autocomplete demo" width="400" height="225" /> | <img src="gifs/imessage.gif" alt="Cotabby autocomplete demo" width="400" height="225" /> |
| <img src="gifs/autocorrect.gif" alt="Cotabby autocorrect demo" width="400" height="225" /> | <img src="gifs/macros.gif" alt="Cotabby inline macros demo" width="400" height="225" /> |

</div>

## Features

- **Ghost-text autocomplete** — AI suggestions inline in almost any macOS text field; `Tab` accepts a word at a time
- **Emoji autocomplete** — type `:rocket:` and accept it without leaving the field
- **Inline macros** — type `/` for quick math, unit and currency conversion, dates, and random values
- **One-key autocorrect** — fix a likely typo with a single keystroke
- **Prediction controls** — choose whether to predict ahead, suggest within words, and show following words
- **Optional screen context** — control visual context independently of the local prediction settings

## Privacy

Privacy is the whole point, so Cotabby's default engines keep generation on your Mac:

- Apple Intelligence and Open Source generation run on-device.
- The optional OpenAI-compatible engine sends a bounded request only to the endpoint you configure;
  that endpoint can be loopback, on your local network, or a public HTTPS service.
- No analytics, no telemetry, no crash reporting.
- A normal install never writes what you type to disk.
- Apart from a configured endpoint, the network is used for model downloads and update checks, not
  suggestion generation.

## Engines

Cotabby generates suggestions in three ways. You choose which in Settings → Engine:

- **Apple Intelligence** — Apple's model, built into macOS 26 or later on supported Macs. Nothing to download.
- **Open Source** — a small AI model you download that runs entirely on your Mac. Works on any supported Mac (macOS 14+), with or without Apple Intelligence.
- **OpenAI-compatible** — a completion or chat endpoint you configure, including local Ollama,
  another LAN host, or a public HTTPS service. Endpoint credentials are stored in Keychain.

If your Mac supports Apple Intelligence, that's the easiest place to start. Otherwise, use the Open Source engine and pick one of the built-in models:

| Model          | Size    | Good for                          |
| -------------- | ------- | --------------------------------- |
| `tabby-2-nano` | ~0.8 GB | Older or low-memory Macs; fastest |
| `tabby-2-mini` | ~1.4 GB | A solid everyday balance          |
| `tabby-2-base` | ~4.5 GB | Higher-quality suggestions        |
| `tabby-2-pro`  | ~5.0 GB | Best quality                      |

Download any of them straight from Cotabby's menu bar.

<details>
<summary><strong>Advanced:</strong> model files, custom models, and how generation works</summary>

<br />

Under the hood, the Open Source engine runs local GGUF *base* models in-process through [llama.cpp](https://github.com/ggerganov/llama.cpp) (via [CotabbyInference](https://github.com/FuJacob/cotabbyinference)). Instead of prompting an instruction-tuned chat model, Cotabby treats the model as a pure text continuer and conditions it on your name, writing style, language, and on-screen context.

| Model          | File                             | Size    | Source                                                                       |
| -------------- | -------------------------------- | ------- | ---------------------------------------------------------------------------- |
| `tabby-2-nano` | `Qwen3.5-0.8B-Base.i1-Q6_K.gguf` | ~0.8 GB | [Hugging Face](https://huggingface.co/mradermacher/Qwen3.5-0.8B-Base-i1-GGUF) |
| `tabby-2-mini` | `Qwen3.5-2B-Base.i1-Q4_K_M.gguf` | ~1.4 GB | [Hugging Face](https://huggingface.co/mradermacher/Qwen3.5-2B-Base-i1-GGUF)   |
| `tabby-2-base` | `gemma-4-E2B.i1-Q6_K.gguf`       | ~4.5 GB | [Hugging Face](https://huggingface.co/mradermacher/gemma-4-E2B-i1-GGUF)       |
| `tabby-2-pro`  | `gemma-4-E4B.i1-Q4_K_M.gguf`     | ~5.0 GB | [Hugging Face](https://huggingface.co/mradermacher/gemma-4-E4B-i1-GGUF)       |

**Bring your own model.** Any GGUF small enough to run on-device works. Drop a `.gguf` file into Cotabby's models folder and refresh the model list from the menu bar. Browse the [unsloth GGUF collection](https://huggingface.co/unsloth) for more variants — smaller quants (`Q3_K_M`, `Q4_K_S`) trade quality for size; larger models give better completions at the cost of memory and per-token latency.

For the full suggestion pipeline, see [ARCHITECTURE.md](ARCHITECTURE.md).

</details>

## Install

**Compatibility:** macOS 14.0 or later. The Apple Intelligence engine needs macOS 26 or later on a supported Mac; on older systems, use the Open Source engine.

### Homebrew

```sh
brew tap FuJacob/cotabby
brew trust --cask fujacob/cotabby/cotabby
brew install --cask cotabby
```

Homebrew 6 requires explicit trust for third-party casks when installing by short name. The trust command above allows only Cotabby's cask, not the entire tap. See [Homebrew Tap Trust](https://docs.brew.sh/Tap-Trust) for details. If your older Homebrew version does not support `brew trust`, skip that line.

Upgrade later with `brew upgrade --cask cotabby`. The tap lives at [FuJacob/homebrew-cotabby](https://github.com/FuJacob/homebrew-cotabby).

### Manual download

Grab the latest release from [cotabby.app](https://cotabby.app) and drag Cotabby into your Applications folder.

## Using Cotabby

Start typing in almost any text field. When a gray suggestion appears:

- **`Tab`** — accept the next word. (Prefer whole phrases? Switch this in Settings → Acceptance Mode.)
- **`` ` `` (backtick)** — accept the entire suggestion at once.
- **`Esc`**, or just keep typing — dismiss it.

Every shortcut is rebindable under Settings → Shortcuts.

## Permissions

Cotabby works inside other apps, so macOS asks for a few permissions. Each one maps to a specific feature, and Cotabby walks you through them on first launch:

- **Accessibility** — read the text and cursor position in the field you're typing in, notice your typing so it knows when to suggest, detect the accept keys, and insert what you accept. macOS 27.3 and later calls this **System & App Protection Override**; when you add Cotabby there, choose **Override System Protections**. With **Choose Apps**, macOS doesn't let Cotabby see your typing, so suggestions never appear.
- **Screen Recording** *(optional)* — capture the area around your cursor for visual context, and to match the ghost text's font, size, and position to the app's own text where the app doesn't report them. Leave it off and everything else still works.

Cotabby blocks generation, presentation, and insertion in password and other secure fields.

## Local Development

Requires Xcode and Command Line Tools. Apple Silicon is strongly recommended for local model performance. For setup, build, test, and contribution workflow details, start with [CONTRIBUTING.md](CONTRIBUTING.md).

```bash
git clone https://github.com/FuJacob/cotabby.git Cotabby
cd Cotabby
scripts/prepare_cotabby_workspace.sh
open build/cotabby-dependencies/Cotabby.xcworkspace
```

Use the **Cotabby Dev** scheme for local work. The workspace pins every package, including
CotabbyInference, to the exact revisions CI and releases build; preparation is automatic there.

If you want to understand the runtime and suggestion pipeline before contributing, read [ARCHITECTURE.md](ARCHITECTURE.md).

## Contributing

Contributions are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for setup, build, and PR guidelines, and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) for community expectations. For a tour of the runtime and suggestion pipeline, read [ARCHITECTURE.md](ARCHITECTURE.md).

## Acknowledgments

- [llama.cpp](https://github.com/ggerganov/llama.cpp), [CotabbyInference](https://github.com/FuJacob/cotabbyinference), [Sparkle](https://github.com/sparkle-project/Sparkle), and [swift-log](https://github.com/apple/swift-log) for runtime, updates, and logging.
- [LaunchAtLogin](https://github.com/sindresorhus/LaunchAtLogin-Modern) for macOS login-item integration.
- Apple's FoundationModels, Accessibility, SwiftUI, and AppKit for on-device generation and macOS integration.
- [GitHub gemoji](https://github.com/github/gemoji) and Hugging Face for the emoji data and downloadable models.
- [SymSpell](https://github.com/wolfgarbe/SymSpell) by Wolf Garbe (MIT) for multilingual autocorrect; frequency dictionaries derive from [Google Ngrams](https://books.google.com/ngrams) (CC BY 3.0) and licensed SCOWL/Hunspell word lists.
- Everyone who filed issues, tested prereleases, and sent pull requests.

## Created by

Originally created by <a href="https://github.com/FuJacob">@FuJacob</a>

Active maintainers:
- <a href="https://github.com/FuJacob">@FuJacob</a>
- <a href="https://github.com/akramj13">@akramj13</a>

Previous maintainers:
- <a href="https://github.com/jam-cai">@jam-cai</a>


## License

Cotabby is licensed under the [GNU Affero General Public License v3.0](LICENSE). You can use, study, modify, and redistribute the app, but if you distribute a modified version or make one available to users over a network, you must provide the corresponding source code under the same license.

Third-party dependencies, emoji data, and downloadable model weights keep their own licenses and usage terms. Bundled third-party notices (SymSpell and the autocorrect frequency dictionary) are reproduced in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
