# AI Stage

**简体中文** | [English](README.en.md)

<p align="center">
  <img src="assets/demo.gif" alt="AI Stage 演示" width="960">
</p>

<p align="center">
  <a href="https://github.com/kekeforever/AI-Stage/releases/download/v1.2.0/AI-Stage-promo-1080p.mp4">🎬 高清宣传片（1080p MP4）</a>
</p>

**AI Stage** 是专为 macOS 打造的原生多模型聚合工作台。把安装在这台 Mac 上的 ChatGPT、Codex、Claude、Gemini、DeepSeek、Cursor、Windsurf、Grok、MiniMax、豆包、Kimi、Cherry Studio 等本地 AI 客户端收拢进同一块屏幕舞台：左侧（或顶部）是常驻毛玻璃控制条，支持**单窗口沉浸切换**与**左右双栏并排对比**，后台任务运行、等待审核与完成状态一目了然。

> macOS 不允许跨进程重父化其他应用的窗口。AI Stage 基于辅助功能（`AXUIElement` / `AXObserver`）、`NSWorkspace` 与 `CGWindowListCopyWindowInfo` 实现原生窗口吸附、双栏分屏、自动隐藏与状态感知。**状态感知不读取聊天正文。**

---

## 核心特性

- **常驻毛玻璃控制条**：支持**左侧垂直边栏**（200pt 展开 / 64pt 紧凑图标）与**顶部横向标签栏**一键切换，可开启**控制条始终置顶**防止被浏览器或 IDE 遮挡。
- **双栏并排分屏（Split Stage）**：右键任意应用即可开启左右并排对比模式，支持一键互换左右主副窗口或退出分屏。
- **快捷提示词投递台（Prompt Launcher）**：在总览顶部输入一次提示词，点击任意 AI 图标即可自动复制并直达对应窗口（`⌘V` 粘贴对比多模型回答）。
- **一键扫描本机 AI 应用**：自动识别 `/Applications` 与 `~/Applications` 中 20+ 款主流 AI 客户端与编程助手。
- **精准本地状态感知与系统通知**：基于进程树聚合（`ps` + `proc_pidinfo`）、只读本地会话/日志适配器（Codex、ChatGPT、Claude MCP、MiniMax、DeepSeek、Gemini、Grok Bot）、Dock 角标与辅助功能审核弹窗检测，后台进入「等待审核」或「任务结束」时支持发送 macOS 原生通知与轻柔提示音。
- **配置备份与迁移**：支持 JSON 配置导入、导出、损坏自动备份恢复（`config.corrupt.json`）及一键恢复默认列表。

---

## 下载安装

前往 [Releases 页面](https://github.com/kekeforever/AI-Stage/releases/latest) 下载最新的 `AI-Stage-<版本>-macOS-arm64.zip`（Apple 芯片，macOS 14.0 或更高版本），解压后把 `AI Stage.app` 拖进「应用程序」文件夹。

该版本为 ad-hoc 签名，未经过 Apple 公证，首次打开时请：

1. 在访达中右键点击 `AI Stage.app` → 选择「打开」→ 再点「打开」；或在终端执行：

   ```bash
   xattr -dr com.apple.quarantine "/Applications/AI Stage.app"
   ```

2. 前往「系统设置 → 隐私与安全性 → 辅助功能」，允许 AI Stage。没有这个权限就无法调整其他应用的窗口。

Intel Mac 请按下面的方式从源码构建。

---

## 环境要求

- Apple Silicon / Intel macOS 14.0（Sonoma）或更高版本
- Swift 5.9+（仅需 Swift Command Line Tools 或 Xcode，零第三方依赖）

## 构建与安装

```bash
chmod +x build-app.sh
./build-app.sh
```

脚本会执行 `swift build -c release`，打包包含高清圆角图标（`packaging/AppIcon.icns`）的 `build/AI Stage.app`，签名后安装到 `/Applications/AI Stage.app`。仅打包不安装：

```bash
INSTALL=0 ./build-app.sh
```

登录钥匙串里如果已经有名为 **AI Stage Local** 的代码签名身份，打包会用它。没有的话这次仍用 ad-hoc，并提示你可以先运行：

```bash
./make-signing-identity.sh
```

它用 openssl 生成一把只用于代码签名的自签证书，导入登录钥匙串，并设成代码签名信任。换成这把身份之后，在「系统设置 → 隐私与安全性 → 辅助功能」里允许一次 AI Stage。以后用同一把身份重新编译、重新安装，系统会把它认成同一个应用，这次授权会留下来。继续用 ad-hoc 的话，每次重装签名都变，需要再允许一次。

运行核心逻辑单元测试（基于 Swift `Testing` 框架，无需完整 Xcode，仅安装 Command Line Tools 即可通过）：

```bash
swift test
```

---

## 全局快捷键

| 快捷键 | 功能 |
| --- | --- |
| `⌥0` | 打开或关闭 AI Stage 总览面板 |
| `⌥1` – `⌥9` | 一键切换并吸附列表中的第 1 至第 9 个 AI 应用 |
| `` ⌥` `` | 在最近使用的两个 AI 应用之间极速闪切 |

---

## 状态判定说明

| 状态 | 含义 |
| --- | --- |
| **未启动** | 本地无对应进程运行（未安装时会额外标注「未安装」） |
| **启动中** | 点击启动后等待进程出现的过渡态（最长 10 秒，已运行进程绝不卡在此状态） |
| **运行中** | 本地会话/日志正在活跃写入，或窗口暴露了停止按钮/进度指示，实时每秒跳动耗时 |
| **等待审核** | 检测到审核弹窗、窗口标题审批关键词、未确认的新增 Dock 角标或状态文件 `awaiting_review` |
| **任务结束** | 后台任务从运行态转为空闲后的未读完成提醒，切入查看后自动归为空闲 |
| **空闲** | 已查阅完毕，等待下一轮指令 |

手动加入列表、但不在内置 AI 目录里的应用（例如 Visual Studio Code、终端）会留在舞台上，切换、吸附和排序保持可用。它们不跑会话、状态文件、Dock 角标或辅助功能任务检测。控制条和总览只显示图标和名称，没有任务状态、状态色条或「未安装」标签；状态数量只统计 AI 应用。设置里仍会在安装包缺失时标注「未安装」。目录按 bundle id、`.app` 文件名或显示名识别，除默认六款外还包括 Cursor、WorkBuddy 等已收录客户端。

外部脚本或 Agent Hook 也可写入 `~/Library/Application Support/AIStage/status/<BundleID>.json`（2 分钟内有效）：

```json
{
  "state": "awaiting_review",
  "detail": "请批准终端命令执行",
  "updatedAt": "2026-11-26T12:00:00Z"
}
```

---

## 代码架构

- `Sources/AIStageCore`：零 AppKit 依赖的纯领域层（数据模型、配置迁移、单屏/双栏几何计算、状态机与通知判定器、进程树聚合、多客户端只读会话解析器、轮询预算与防抖门控）。
- `Sources/AIStageApp`：macOS 原生界面与系统桥接层：
  - `StageController.swift`：核心状态编排、工作区同步、双栏分屏调度与提示词投递
  - `WindowBridge.swift`：基于 `refcon` 的 `AXObserver` 窗口生命周期追踪与尺寸吸附
  - `ProcessProbe.swift` / `SessionProbe.swift`：线程安全的进程树采样与会话探针
  - `AppDiscoveryService.swift` / `IconRepository.swift` / `NotificationService.swift`：应用发现、Retina 图标缓存与系统通知服务
  - `Theme.swift` / `Components.swift` / `StripView.swift` / `OverviewView.swift` / `SettingsView.swift` / `Windows.swift`：毛玻璃 UI 组件体系
- `packaging/`：`Info.plist` 与高清 `AppIcon.icns`
- `assets/`：高清图标预览 `app-icon.png`
- `Tests/AIStageCoreTests`：覆盖几何布局、状态流转、角标去重、通知触发、会话解析与配置迁移的单元测试套件
- `orchestrator/`：独立的 Python 调度核心。它用 DeepSeek 或规则选桌面客户端，AI Stage 再用辅助功能打开新对话、粘贴并读回回复。

---

## 多智能体调度

总览和菜单里的「任务调度」把任务派到 Antigravity、Codex、DeepSeek 或 MiniMax 的桌面应用里。AI Stage 会新开一轮对话、粘贴、发送，再把回复摆回面板。不需要 git 仓库。Claude 默认不参与。

调度核心不打进应用包里。打开「任务调度」时，如果本机 `127.0.0.1:8765` 没有服务，AI Stage 会自己启动 `orchestrator/.venv` 里的 `orch serve`。第一次先建好这个环境：

```bash
./setup-orchestrator.sh
# 或：SETUP_ORCH=1 ./build-app.sh
```

需要 Homebrew 的 Python 3.12（`brew install python@3.12`）。它只监听 `127.0.0.1`。图形发送默认关闭，必须先指定允许的工作区。安装、各 CLI 的登录方式和路由规则见 [orchestrator/README.md](orchestrator/README.md)。

---

## 许可证

本项目采用 [MIT License](LICENSE) 开源。

Copyright (c) 2026 LIEAST
