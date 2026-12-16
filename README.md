<p align="center">
  <img src="docs/banner.png" alt="SkyKite — Point. Speak. Done. Pure Swift macOS AI Assistant" width="100%" />
</p>

<p align="center">
  <strong>A pure-Swift, open-source alternative to OpenAI Skydive for macOS. Point. Speak. Done.</strong><br/>
  Watches your screen, guides you, and acts without getting in the way — including hands-free single-app background control.
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/shayne-snap/SkyKite/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/shayne-snap/SkyKite/ci.yml?branch=main&style=flat-square&logo=github&label=CI" alt="CI" /></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-15171C?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Swift-6-F2543B?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
  <img src="https://img.shields.io/badge/Runtime-Zero%20Electron%20%C2%B7%20Zero%20Python-1FA971?style=flat-square" alt="Zero Electron Zero Python" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-5A606C?style=flat-square" alt="MIT License" /></a>
</p>

---

**SkyKite** is a lightweight, single-process **native macOS AI computer-use agent** built entirely with SwiftUI, AppKit, `ScreenCaptureKit`, Accessibility, and `URLSession`. No Electron wrapper, no Python daemon, no background proxy — just a tiny menu-bar app and a floating coral origami kite that stays invisible until you call it.

## Why SkyKite?

Most macOS computer-use agents hijack your entire screen and mouse pointer, or ship heavy Electron/Python runtimes. **SkyKite** takes a calmer, native-first approach:

<table>
  <tr>
    <td width="52%" valign="top">
      <strong>Restrict to a Single App</strong><br/>
      Pick any open app (e.g. <code>Notes</code>, <code>Safari</code>, <code>Terminal</code>) from the scope menu. SkyKite restricts both screen capture and actions strictly to that one app (bound to its PID &amp; start time), keeping your other windows private and untouched.
    </td>
    <td width="48%" align="center">
      <img src="docs/app-scope.png" alt="SkyKite single-app scope picker menu" width="320" />
    </td>
  </tr>
  <tr>
    <td width="52%" valign="top">
      <strong>Hands-Free Background Mode (Keep Your Mouse)</strong><br/>
      While locked to a target app, SkyKite drives it via Accessibility and targeted process events — <strong>your real mouse cursor never gets hijacked</strong>, so you can keep working in other windows while tasks finish in the background.
    </td>
    <td width="48%" align="center">
      <img src="docs/background-mode.png" alt="SkyKite Background Mode targeting Notes" width="320" />
    </td>
  </tr>
  <tr>
    <td width="52%" valign="top">
      <strong>Full-Screen Voice, Live &amp; Safe Preview</strong><br/>
      Switch back to <strong>All Screen</strong> anytime for direct Gemini multimodal voice (<code>⌥Space</code>), continuous <strong>Live</strong> mode, and instant human takeover (move mouse or press <code>Esc × 2</code>) — or use <strong>Preview only</strong> / <strong>10s Demo</strong> to see planned steps without clicking.
    </td>
    <td width="48%" align="center">
      <img src="docs/popover-dark.png" alt="SkyKite Menu Bar Popover Dark Mode" width="320" />
    </td>
  </tr>
</table>

## Highlights

- **Pure Swift, Single Process** — Fast launch, tiny memory footprint, native macOS UI, zero external runtime dependencies.
- **Voice, Live & Text** — Type a command, hold `⌥Space` for push-to-talk (with direct multimodal audio pass-through on Gemini), or toggle **Live** mode for continuous real-time vision + voice conversations.
- **Bring Your Own Model** — Works with **Google Gemini** (including Gemini Live), **OpenAI** (including Realtime), **Anthropic Claude**, **OpenRouter**, and local **Ollama** vision models.
- **Only 2 Core Permissions** — Requires just **Screen Recording** and **Accessibility** (plus **Microphone** on demand for voice). No Input Monitoring needed.

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/popover.png" alt="SkyKite Menu Bar Popover (Light)" width="340" /><br/>
      <sub>Menu-bar popover (Light)</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/settings.png" alt="SkyKite Single-Page Settings" width="340" /><br/>
      <sub>Clean single-page Settings</sub>
    </td>
  </tr>
</table>

## Quick Start

### Requirements
- **macOS 14 (Sonoma)** or newer
- **Swift 6** (Xcode Command Line Tools is enough — no full Xcode or Python required)

### Build & Launch

```bash
git clone https://github.com/shayne-snap/SkyKite.git
cd SkyKite
make app
make open
```

`make app` builds a standalone, signed `app/build/SkyKite.app` (automatically picking your local Developer ID or Apple Development certificate if available so macOS permissions survive rebuilds).

### First Run
1. Click the **SkyKite** origami kite icon in your menu bar.
2. Want to see how it works before granting permissions? Click **Try Demo** (or pick **All Screen ▾ → Run 10s Demo**) for an offline, zero-permission dry run.
3. Add an API key for your preferred provider (stored only in your macOS login Keychain) and grant **Screen Recording** + **Accessibility**.
4. Type a request, press `↑/↓` to recall previous prompts, hold **`⌥Space`** to speak, or click **Live**.

## Modes & Scopes

| Scope | Sees | Actions |
| :--- | :--- | :--- |
| **All Screen** | Main display | Drives real mouse & keyboard; instant handover when you move/type |
| **Background** | One chosen app's window | Uses Accessibility & targeted events; your real cursor stays free |
| **Preview only** | Main display | Plans steps and draws highlights without clicking anything |
| **10s Demo** | Synthetic frame | Offline scripted walkthrough; zero API keys or permissions |

## Supported Providers

| Provider | Vision & Control | Voice / Live |
| :--- | :--- | :--- |
| **Gemini** *(recommended)* | `gemini-3.1-flash-lite` (or any Gemini vision model) | Direct multimodal push-to-talk + **Gemini Live** |
| **OpenAI** | `gpt-5.4` / `gpt-4o` | Push-to-talk (Whisper) + **OpenAI Realtime** |
| **Anthropic** | `claude-sonnet-4-6` | Text (or pair with OpenAI/Gemini for voice) |
| **OpenRouter** | Any vision model (`google/gemini-...`, etc.) | Direct multimodal audio on Gemini models |
| **Local (Ollama)** | Local vision models (e.g. `qwen2.5vl`) | Text (100% local, no cloud API key required) |

## Architecture

SkyKite is organized as a clean 4-layer Swift package inside [`app/`](app/Package.swift):

- **`SkyKiteCore`** — Pure Foundation command grammar, coordinate mapping, event planning, safety policy, and provider catalog.
- **`SkyKiteAgent`** — In-process LLM planner (streaming SSE, native audio pass-through, Gemini Live & OpenAI Realtime sessions, visual verification, and Accessibility element resolution).
- **`SkyKiteClient`** — Native macOS layer (`ScreenCaptureKit`, Accessibility actions, `CGEvent` posting, instant takeover tap, and the floating Coral Kite overlay).
- **`SkyKiteApp`** — Minimal SwiftUI + AppKit menu-bar popover, single-page settings, and global push-to-talk hotkey.

## Development

```bash
make test        # Run all Swift unit & offline integration tests
make app-debug   # Fast debug build of app/build/SkyKite.app
make doctor      # Check macOS permissions, display geometry, and keyboard layout
make demo        # Run an offline scripted dry-run in the terminal
```

## Privacy & Security

- All API calls go directly from `SkyKite.app` to the model provider you choose — no intermediary servers.
- API keys are stored exclusively in the macOS login Keychain (`ai.skykite.app`) and never written to disk or logs.
- No prompt/task history database is saved to disk.
- See [SECURITY.md](SECURITY.md) for full details on permissions, capture scope, and safety controls.

## License

Licensed under the [MIT License](LICENSE).
