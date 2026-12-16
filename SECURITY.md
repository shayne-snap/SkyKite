# Security & Privacy

SkyKite is designed to keep screen capture, credentials, and desktop control transparent and firmly under your control.

## Network & Data Flow
- **Direct in-process calls**: All vision, text, and audio requests are sent directly from `SkyKite.app` to the model provider you explicitly configure in Settings (Gemini, OpenAI, Anthropic, OpenRouter, or your local Ollama instance). SkyKite runs no intermediary proxy, web server, or background daemon.
- **No disk history**: SkyKite does not persist screenshots or task history databases to disk. Diagnostic logs contain high-level status lines only and never record typed secrets or API keys.

## Credentials
- API keys are stored exclusively in your macOS login Keychain under service `ai.skykite.app` (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and are never written to plain-text config files, environment files, or logs.

## Permissions
SkyKite uses standard macOS TCC permissions and never bypasses system controls:
- **Screen Recording**: Captures your display (in **All Screen** / **Preview only**) or a single chosen app window (in **Background**) only while a session is active.
- **Accessibility**: Sends clicks/keystrokes when requested and runs a pass-through `CGEventTap` to detect user takeover and `Esc × 2` emergency stop.
- **Microphone** *(optional)*: Requested only when you use push-to-talk (`⌥Space`) or **Live** mode.

## Safety Controls
- **Instant human takeover**: Moving your mouse or pressing a key immediately interrupts any active **All Screen** action and returns control to you.
- **Emergency stop**: Pressing `Esc` twice quickly halts all active actions and releases any held keys or mouse buttons.
- **Background scope binding**: **Background** mode binds to a specific target process ID and start time; if the app exits or restarts, the session stops automatically.
- **Risky action confirmation**: Enabled by default in Settings to ask before high-impact actions such as sending messages, deleting files, or submitting payments.

## Reporting a Vulnerability
If you discover a security issue in SkyKite, please open a private security advisory on GitHub rather than filing a public issue.
