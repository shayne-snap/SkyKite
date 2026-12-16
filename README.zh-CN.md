<p align="center">
  <img src="docs/banner.png" alt="SkyKite — Point. Speak. Done." width="100%" />
</p>

<p align="center">
  <strong>OpenAI Skydive 的开源 macOS 替代方案。Point. Speak. Done.（指哪说哪，即刻完成）</strong><br/>
  一款轻快、不打扰的 Mac 桌面助手——看得见屏幕、听得懂语音，帮你做事也不抢你的鼠标。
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

## 为什么好用

<table>
  <tr>
    <td width="52%" valign="top">
      <strong>1. 限定只操作某一个 App</strong><br/>
      在菜单栏直接勾选单个应用（比如 <strong>备忘录</strong>、<strong>Safari</strong> 或 <strong>终端</strong>），SkyKite 只看、只操作这一个应用，桌面上的其他窗口完全私密、不受打扰。
    </td>
    <td width="48%" align="center">
      <img src="docs/app-scope.png" alt="在 SkyKite 中选择单个应用" width="310" />
    </td>
  </tr>
  <tr>
    <td width="52%" valign="top">
      <strong>2. 后台干活，不抢你的鼠标</strong><br/>
      不像传统控屏工具那样一运行就接管整台电脑，SkyKite 可以在你指定的应用里安静干活，<strong>你的鼠标照常用来处理其他工作</strong>。
    </td>
    <td width="48%" align="center">
      <img src="docs/background-mode.png" alt="SkyKite 在 Notes 中后台执行" width="310" />
    </td>
  </tr>
  <tr>
    <td width="52%" valign="top">
      <strong>3. 语音、实时对话、打字都顺手</strong><br/>
      按住 <code>⌥Space</code> 直接说话，打开 <strong>Live</strong> 边看屏幕边实时交流，或者敲一行字。需要跨应用全屏操作时，随时切回 <strong>All Screen</strong>。
    </td>
    <td width="48%" align="center">
      <img src="docs/popover-dark.png" alt="SkyKite 深色模式菜单栏弹窗" width="310" />
    </td>
  </tr>
</table>

- **控制权永远在你手里** — 全屏操作时动一下鼠标或敲任意键立刻交还控制权；连按两下 `Esc` 立即急停；发送、删除、付款等敏感操作默认先问你确认。
- **不给权限也能先体验** — 内置 **10s Demo** 与 **Preview only（仅预览）**，零权限也能先看它怎么规划、怎么在屏幕上画框指路。
- **极简原生 Mac 体验** — 秒开不占内存，平时只留一枚小纸鸢在菜单栏，核心只需 **2 项系统权限**（屏幕录制 + 辅助功能）。
- **自由选择模型** — 支持 **Gemini**、**OpenAI**、**Claude**、**OpenRouter** 以及本地 **Ollama**，API Key 只存在 macOS 钥匙串里，直连模型服务商。

## 快速开始

需要 **macOS 14+** 与命令行工具（`xcode-select --install`）。

```bash
git clone https://github.com/shayne-snap/SkyKite.git
cd SkyKite
make app
make open
```

1. 点击菜单栏里的 **SkyKite** 珊瑚橙纸鸢图标。
2. 想先看效果？点 **Try Demo** 零配置看 10 秒演示；准备开用时，填入 API Key 并开启 **屏幕录制** 和 **辅助功能** 即可。
3. 输入一句话、按住 **`⌥Space`** 说话，或者点 **Live** 实时对话。

## 四种使用方式

| 模式 | 适合场景 |
| :--- | :--- |
| **Background（单应用后台）** | 让 SkyKite 在某一个应用里帮你干活，你继续在别的窗口正常办公、不抢鼠标。 |
| **All Screen（全屏）** | 需要跨多个应用协同完成任务，随时动一下鼠键即可接管。 |
| **Preview only（仅预览）** | 只在屏幕上高亮指路和展示计划步骤，绝不产生真实点击。 |
| **10s Demo（离线演示）** | 无需 API Key 和系统权限，10 秒看懂玩法。 |

## 支持的模型

- **Google Gemini** *（推荐）* — 综合体验最快，支持 `⌥Space` 语音直说与 **Gemini Live**。
- **OpenAI** — 视觉控屏、语音输入与 **OpenAI Realtime**。
- **Anthropic Claude** — 出色的屏幕理解与多步推理能力。
- **OpenRouter** — 一个 Key 自由切换海量视觉模型。
- **Ollama（本地）** — 完全离线在本地 Mac 上跑视觉模型，无需云端 Key。

## 界面一览

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/popover.png" alt="SkyKite 菜单栏弹窗" width="330" /><br/>
      <sub>极简菜单栏弹窗</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/settings.png" alt="SkyKite 单页设置" width="330" /><br/>
      <sub>清晰单页设置</sub>
    </td>
  </tr>
</table>

## 隐私与安全

- **无任何中转服务器** — 所有请求直接从你的 Mac 发往你选择的模型服务商。
- **仅存系统钥匙串** — API Key 保存在 macOS 登录钥匙串，不写明文文件。
- **不落盘历史记录** — 磁盘上不保存截图或历史任务数据库。
- 详见 [SECURITY.md](SECURITY.md)。

<details>
<summary>开发者命令</summary>

```bash
make test        # 运行完整测试套件
make app-debug   # 快速构建调试版
make doctor      # 检查系统权限与显示器信息
```

</details>

## 开源许可

[MIT License](LICENSE)
