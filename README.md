<p align="center">
  <img src="docs/banner.png" alt="SkyKite — Point. Speak. Done." width="100%" />
</p>

<p align="center">
  <strong>An open-source alternative to OpenAI Skydive for macOS. Point. Speak. Done.</strong><br/>
  A fast, lightweight Mac assistant that sees your screen, listens to your voice, and gets things done — without taking over your Mac.
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/shayne-snap/SkyKite/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/shayne-snap/SkyKite/ci.yml?branch=main&style=flat-square&logo=github&label=CI" alt="CI" /></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-15171C?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-5A606C?style=flat-square" alt="MIT License" /></a>
</p>

---

## What Makes SkyKite Different

<table>
  <tr>
    <td width="52%" valign="top">
      <strong>1. Lock It to One App</strong><br/>
      Pick a single app — like <strong>Notes</strong>, <strong>Safari</strong>, or <strong>Terminal</strong> — right from the menu bar. SkyKite only sees and touches that app, keeping the rest of your screen private.
    </td>
    <td width="48%" align="center">
      <img src="docs/app-scope.png" alt="Pick a single app in SkyKite" width="310" />
    </td>
  </tr>
  <tr>
    <td width="52%" valign="top">
      <strong>2. Runs in the Background — Keep Your Mouse</strong><br/>
      Unlike full-screen agents that hijack your cursor, SkyKite can work quietly inside your chosen app while <strong>you keep using your mouse and other windows normally</strong>.
    </td>
    <td width="48%" align="center">
      <img src="docs/background-mode.png" alt="SkyKite working in the background inside Notes" width="310" />
    </td>
  </tr>
  <tr>
    <td width="52%" valign="top">
      <strong>3. Speak, Go Live, or Type</strong><br/>
      Hold <code>⌥Space</code> to talk, turn on <strong>Live</strong> for a real-time conversation while it watches your screen, or type a quick command. Need full-desktop help? Switch to <strong>All Screen</strong> anytime.
    </td>
    <td width="48%" align="center">
      <img src="docs/popover-dark.png" alt="SkyKite menu bar popover in Dark Mode" width="310" />
    </td>
  </tr>
</table>

- **You're always in charge** — Move your mouse or tap any key to take back control immediately, press `Esc` twice to stop everything, and confirm risky actions (sending, deleting, paying) before they happen.
- **Try before you grant permissions** — Run the built-in **10s Demo** or **Preview only** mode to see what SkyKite would do without clicking a thing.
- **Lightweight native Mac app** — Launches in a blink, lives quietly in your menu bar, and only needs **2 permissions** (Screen Recording + Accessibility).
- **Use your favorite AI** — Works with **Gemini**, **OpenAI**, **Claude**, **OpenRouter**, or local **Ollama**. Your API key stays in macOS Keychain and connects directly to your chosen provider.

## Get Started

Requires **macOS 14+** and Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/shayne-snap/SkyKite.git
cd SkyKite
make app
make open
```

1. Click the **SkyKite** kite icon in your menu bar.
2. Click **Try Demo** to see a quick 10-second walkthrough with zero setup — or paste your API key and allow **Screen Recording** & **Accessibility**.
3. Type a request, hold **`⌥Space`** to speak, or click **Live**.

## Four Simple Ways to Use It

| Mode | Best for |
| :--- | :--- |
| **Background (Single App)** | Let SkyKite work inside one app (Notes, Safari, Terminal…) while you keep using your Mac. |
| **All Screen** | Full-desktop tasks across multiple apps — move your mouse anytime to take over. |
| **Preview only** | Point out buttons and plan steps on screen without clicking anything. |
| **10s Demo** | Try SkyKite right away with no API key or permissions. |

## Supported AI Models

- **Google Gemini** *(recommended)* — Fastest all-around experience, native voice (`⌥Space`), and **Gemini Live**.
- **OpenAI** — Full vision control, voice input, and **OpenAI Realtime**.
- **Anthropic Claude** — Strong reasoning and screen understanding.
- **OpenRouter** — Switch across hundreds of vision models with one key.
- **Ollama (Local)** — Run vision models 100% locally on your Mac with no cloud API key.

## Clean, Minimal Interface

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/popover.png" alt="SkyKite Popover (Light)" width="330" /><br/>
      <sub>Menu bar popover</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/settings.png" alt="SkyKite Settings" width="330" /><br/>
      <sub>One-page settings</sub>
    </td>
  </tr>
</table>

## Privacy & Safety

- **No middleman servers** — Requests go straight from your Mac to the AI provider you choose.
- **Keychain only** — API keys are stored in macOS Keychain and never written to plain files.
- **No saved history** — SkyKite does not store screenshots or task history on disk.
- Details in [SECURITY.md](SECURITY.md).

<details>
<summary>For developers</summary>

```bash
make test        # Run the Swift test suite
make app-debug   # Faster debug build
make doctor      # Check macOS permissions and display setup
```

</details>

## License

[MIT License](LICENSE)
