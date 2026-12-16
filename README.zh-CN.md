<p align="center">
  <img src="docs/banner.png" alt="SkyKite — Point. Speak. Done. 纯 Swift 原生 macOS AI 桌面助手" width="100%" />
</p>

<p align="center">
  <strong>OpenAI Skydive 的纯 Swift 开源 macOS 替代方案。Point. Speak. Done.（指哪说哪，即刻完成）</strong><br/>
  看得见屏幕、听得懂语音、既能指路也能代劳——还支持不抢鼠标的单应用后台操控。
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/shayne-snap/SkyKite/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/shayne-snap/SkyKite/ci.yml?branch=main&style=flat-square&logo=github&label=CI" alt="CI" /></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-15171C?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Swift-6-F2543B?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
  <img src="https://img.shields.io/badge/Runtime-无%20Electron%20%C2%B7%20无%20Python-1FA971?style=flat-square" alt="无 Electron 无 Python" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-5A606C?style=flat-square" alt="MIT License" /></a>
</p>

---

**SkyKite** 是一款轻量、单进程的 **原生 macOS 开源 AI 控屏助手**，100% 基于 SwiftUI、AppKit、`ScreenCaptureKit`、Accessibility 与 `URLSession` 构建。无需 Electron、无需 Python 环境或本地后台代理——平时安静藏在菜单栏，唤醒时化作一枚轻盈的珊瑚橙折纸风筝为你指路或代操。

## 为什么选择 SkyKite？

相比常见“一启动就抢占全屏鼠标”或打包 Electron / Python 运行时的桌面 Agent，**SkyKite** 专注更克制、更原生的 macOS 体验：

<table>
  <tr>
    <td width="52%" valign="top">
      <strong>限定只操作单个 App（视野与权限隔离）</strong><br/>
      在右上角作用域菜单里直接勾选任意一个运行中的应用（如 <code>Notes</code>、<code>Safari</code>、<code>Terminal</code>）。SkyKite 会按进程 PID 与启动时间绑定该应用，画面采集与点击输入都<strong>严格限制在这一个 App 内</strong>，其他窗口完全隐私、互不干扰。
    </td>
    <td width="48%" align="center">
      <img src="docs/app-scope.png" alt="SkyKite 单应用作用域选择菜单" width="320" />
    </td>
  </tr>
  <tr>
    <td width="52%" valign="top">
      <strong>后台无打扰执行（不抢鼠标）</strong><br/>
      锁定目标应用后，SkyKite 通过辅助功能与定向进程事件在后台完成输入和点击——<strong>不会抢占你的真实鼠标和焦点</strong>，你可以继续在别的窗口正常办公。
    </td>
    <td width="48%" align="center">
      <img src="docs/background-mode.png" alt="SkyKite 后台单应用模式执行中" width="320" />
    </td>
  </tr>
  <tr>
    <td width="52%" valign="top">
      <strong>全屏语音 / Live 与安全预演</strong><br/>
      需要全屏协作时随时切回 <strong>All Screen</strong>，支持 <code>⌥Space</code> Gemini 多模态语音直传与 <strong>Live</strong> 实时对话，动一下鼠标或连按两下 <code>Esc</code> 立即接管；也可随时切换 <strong>Preview only</strong> 只画高亮框指路而不产生真实点击。
    </td>
    <td width="48%" align="center">
      <img src="docs/popover-dark.png" alt="SkyKite 菜单栏弹窗深色模式" width="320" />
    </td>
  </tr>
</table>

## 核心特性

- **纯 Swift 单进程** — 启动极快、内存极低、macOS 原生质感，零外部运行时依赖。
- **语音、Live 与文字三合一** — 支持输入指令、按住 **`⌥Space`** 说话（Gemini 原生多模态音频直传，跳过独立 STT），以及一键开启 **Live** 实时音视频对话。
- **自由接入主流与本地模型** — 支持 **Google Gemini**（含 Gemini Live）、**OpenAI**（含 Realtime）、**Anthropic Claude**、**OpenRouter** 以及本地 **Ollama** 视觉模型。
- **极简 2 项核心权限** — 只需 **屏幕录制** + **辅助功能**（语音时再按需授权麦克风），无需单独开启输入监控。

## 更多界面

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/popover.png" alt="SkyKite 菜单栏弹窗（浅色）" width="340" /><br/>
      <sub>菜单栏弹窗（浅色）</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/settings.png" alt="SkyKite 单页设置" width="340" /><br/>
      <sub>简洁单页设置</sub>
    </td>
  </tr>
</table>

## 快速开始

### 环境要求
- **macOS 14 (Sonoma)** 或更新版本
- **Swift 6**（仅需 Command Line Tools，无需安装完整 Xcode，也无需 Python）

### 构建与运行

```bash
git clone https://github.com/shayne-snap/SkyKite.git
cd SkyKite
make app
make open
```

`make app` 会生成独立可运行的 `app/build/SkyKite.app`，并自动检测本机 `Developer ID` 或 `Apple Development` 证书签名，确保重新编译后系统权限不丢失。

### 首次使用
1. 点击菜单栏中的 **SkyKite** 纸鸢图标。
2. 授权前想先看效果？直接点卡片上的 **Try Demo**（或顶部 `All Screen ▾ → Run 10s Demo`），零权限、零 Key 体验 10 秒演示。
3. 填入你的 API Key（仅保存在 macOS 登录钥匙串）并授予 **Screen Recording** 与 **Accessibility** 权限。
4. 输入任务（支持 `↑/↓` 翻查最近指令）、按住 **`⌥Space`** 说话，或点 **Live** 实时交互。

## 作用域说明

| 作用域 | 可见画面 | 执行行为 |
| :--- | :--- | :--- |
| **All Screen** | 主显示器 | 使用真实鼠键操作；你一动鼠键立刻交还控制权 |
| **Background** | 指定应用的窗口 | 通过辅助功能与定向事件在后台操作，不抢占系统光标 |
| **Preview only** | 主显示器 | 仅调用模型规划并在屏幕高亮预览，不触发真实点击 |
| **10s Demo** | 离线合成画面 | 内置固定脚本演示，无需 Key 与系统权限 |

## 架构说明

位于 [`app/`](app/Package.swift) 的纯 Swift 四层架构：

- **`SkyKiteCore`** — 纯 Foundation 核心（命令解析、坐标映射、事件规划、安全策略、模型目录）。
- **`SkyKiteAgent`** — 进程内 AI 规划引擎（SSE 流式调用、多模态音频直传、Gemini Live / OpenAI Realtime、视觉校验、AX 元素解析）。
- **`SkyKiteClient`** — macOS 系统交互层（`ScreenCaptureKit` 采帧、辅助功能执行、`CGEvent` 注入、接管急停监听、珊瑚橙纸鸢悬浮伴侣）。
- **`SkyKiteApp`** — 极简 SwiftUI + AppKit 菜单栏弹窗、单页设置与全局语音热键。

## 开发命令

```bash
make test        # 运行完整 Swift 单元测试与离线集成测试
make app-debug   # 快速构建 Debug 版 SkyKite.app
make doctor      # 检查系统权限、显示器几何参数与键盘布局
make demo        # 在终端运行离线脚本预演
```

## 隐私与安全

- 所有模型请求均由 `SkyKite.app` 进程内直连你配置的模型提供商，无任何中转服务。
- API Key 仅存放在 macOS 登录钥匙串（`ai.skykite.app`），绝不写入配置文件或日志。
- 磁盘上不保存历史任务记录数据库。
- 详见 [SECURITY.md](SECURITY.md)。

## 开源许可

本项目采用 [MIT License](LICENSE) 开源。
