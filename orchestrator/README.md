# 图形界面调度

调度核心是 Python，不放进 AI Stage 进程里。它只做一件事：选一个或多个桌面 AI 客户端，让 AI Stage 用辅助功能打开**新对话**、粘贴任务、发送、等它做完，再把回复放回面板。

没有命令行适配器，没有 git worktree，也不需要仓库才能派任务。项目目录是可选项：会写进提示；支持工作区的客户端会尽量在这个目录里开新对话。

## 安装

macOS 自带的 `python3` 是 3.9，不够用。用 Homebrew 的 Python 3.12：

```bash
./setup-orchestrator.sh
# 或：SETUP_ORCH=1 ./build-app.sh
```

脚本会在 `orchestrator/.venv` 里装好 `orch`。AI Stage 打开时如果 `127.0.0.1:8765` 没有人应答，会自己启动它。已经有一个在跑就不会再起第二个。日志在 `~/Library/Logs/AIStage/orch.log`。

## 路由

面板里填 DeepSeek 的 API 密钥。密钥进 macOS 钥匙串，不进 `config.json`，也不会写进日志。核心通过环境变量 `AI_STAGE_DEEPSEEK_API_KEY` 或本机接口拿到它，请求 `https://api.deepseek.com/chat/completions`，模型 `deepseek-chat`。

DeepSeek 返回要交给谁，以及一句中文理由。没有密钥或请求失败时，按规则选：比较类任务走赛马，其余走当前最合适的一个。Claude 默认停用（账号是 Organization disabled），不参与路由。

策略：

- **自动**：DeepSeek 选 1 个，或 2 个赛马。
- **单个**：你指定客户端。
- **赛马**：同一条任务发给 2 到 3 个客户端，回复并排。有密钥时 DeepSeek 可以评谁更好。
- **流水线**：A 写方案，方案贴进 B 执行，再贴进 C 审查。人不够就复用。

同一个客户端的任务排队。不同客户端可以同时跑，但聚焦和剪贴板全局加锁。汤普森采样还在，奖励来自你点的赞/踩，或赛马时 DeepSeek 的评判。说明文字不直接甩分数，分数在「详情」里。

每个客户端默认不允许发送。面板上打开「允许发送」之后才会真的粘贴。试运行只定位输入框。

## 客户端

选择器在 `config/clients.json`（菜单、按钮、输入框、完成条件）。同一份内容编译进 AI Stage，启动时不读资源包。要改本机选择器而不重新编译，把 JSON 放到 `~/Library/Application Support/AIStage/clients.json`。改调度器读的那份后重启 `orch`。

| 客户端 | 应用 | 新对话 |
| --- | --- | --- |
| Antigravity | Gemini.app | File > New Chat。窗口标题含 New chat |
| Codex | ChatGPT.app | File > New Chat，并切到 Codex 模式 |
| DeepSeek | DeepSeek Harness.app | 按钮 New session |
| MiniMax Code | MiniMax Code.app | 新建任务 / 新建无项目任务 |
| Claude | Claude.app | 默认停用 |

发完之后会把应用恢复成原来的隐藏或显示状态。Antigravity 平时是隐藏的，做完会再藏起来。

## 命令

```bash
orch serve
orch run "写一段说明" --project ~/src/demo --strategy auto
orch run "只看会派给谁" --decide-only
orch agents
orch gui-dryrun antigravity
```

## 测试

```bash
cd orchestrator
python3 -m pytest
```

路由（用假的 DeepSeek）、客户端档案、图形桥的探测，都在 Linux 上跑。真正的辅助功能点击、新对话和回复读取，只能在 Mac 上验。
