# 多智能体调度

这是 AI Stage 旁边的第一版调度器。你丢进一个编程任务，它决定派给谁、走命令行还是图形界面，让每个智能体在自己的 git worktree 里改代码，再把 diff 和测试结果摆在一起，由你点「采纳」。

调度核心是 Python，不放进 AI Stage 进程里：AI Stage 每次重新签名都会丢掉辅助功能授权，核心分开之后，重装应用不会打断正在跑的任务。碰屏幕的部分留在 AI Stage 里，因为辅助功能授权在那里。

这一版真正能跑通的命令行只有 **Codex**（本机摸底时已经登录）。Antigravity、Claude Code、DeepSeek 的适配器都写了，但登录或密钥还没就绪时会报「不可用」，路由器会跳过它们。MiniMax 没有任务 CLI，图形发送留到下一版，这一版只能定位它的输入框。

## 安装

需要 Python 3.11 或更高版本。唯一的第三方依赖是 PyYAML。

建议用虚拟环境装，不要装进系统 Python。macOS 自带的 `python3` 是 3.9，版本不够；这台 Mac 上 Homebrew 的 Python 3.12 在 `/opt/homebrew/bin/python3.12`。

```bash
cd orchestrator
/opt/homebrew/bin/python3.12 -m venv .venv
.venv/bin/python -m pip install -e ".[dev]"
.venv/bin/orch --help
```

仓库根目录也可以直接：

```bash
./setup-orchestrator.sh
```

它用 Homebrew 的 `python3.12` 在 `orchestrator/.venv` 里装好 `orch`。编译应用时加上 `SETUP_ORCH=1 ./build-app.sh` 会做同一件事。AI Stage 默认找 `~/Applications/AI-Stage-github/orchestrator/.venv/bin/orch`，找不到再找 PATH 里的 `orch`。要换位置，在 `~/Library/Application Support/AIStage/config.json` 里写 `orchestratorCommand`。

（`.venv/` 已经在 `.gitignore` 里。）

可执行文件是 `orch`。没装到 PATH 里时也可以：

```bash
python3 -m orch --help
```

状态、令牌和 SQLite 历史默认写在：

- macOS：`~/Library/Application Support/AIStage/`
- Linux：`~/.local/share/ai-stage/`

这个目录和 AI Stage 的配置在同一处，这样面板能读到令牌。不要把这个目录提交进仓库，里面有本机令牌。

## 配置

默认配置是 `orchestrator/config/agents.yaml`。要改本机路径或打分，复制一份到支持目录的 `orchestrator.yaml`，调度器会优先读它。环境变量 `AI_STAGE_ORCH_CONFIG` 也可以指向一份配置。

这台 Mac 上四个 CLI 都不在 PATH 里，配置里写的是绝对路径：

| 智能体 | 可执行文件 |
| --- | --- |
| Codex | `/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex` |
| Antigravity | `/Applications/Gemini.app/Contents/Helpers/agy` |
| Claude Code | `~/Library/Application Support/Claude/claude-code/*/*/claude.app/Contents/MacOS/claude`（版本和哈希会变，用 glob 取最新的） |
| DeepSeek | `/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh` |

Codex 必须显式写模型。`~/.codex/config.toml` 里的默认模型 `gpt-6-astra` 在 ChatGPT 账号下会失败，配置里固定为 `gpt-6-luna`。非交互调用还会带上 `-s workspace-write` 和 `-c approval_policy="never"`，否则它会拒绝需要人工批准的操作。

## 命令

只看会派给谁，不真正执行：

```bash
orch run "给解析器补一个单元测试" --repo ~/src/my-app --decide-only
```

真正执行。结束后在隔离目录里跑测试：

```bash
orch run "给解析器补一个单元测试" --repo ~/src/my-app --test "pytest -q"
```

策略：`--strategy auto|single|race|pipeline`。`auto` 在省钱或只有一个可用智能体时走单个；难题重构走「方案 → 实现 → 审查」；其他难题且不赶成本时让前两名赛马，用测试结果分先后。

指定某个人：`--agent codex`。只要命令行或只要图形界面：`--mode cli` 或 `--mode gui`。

给 AI Stage 面板用的本地服务（只监听 127.0.0.1）：

```bash
orch serve
```

查看谁现在能用。额度冷却中的会标成不可用，并写明到几点：

```bash
orch agents
```

让正在运行的 AI Stage 只定位输入框，不粘贴、不发送：

```bash
orch gui-dryrun antigravity
```

预览可以丢弃的隔离目录。默认不删除；只有历史里明确记成「可以丢」的才会出现在预览里。这份历史不认识的目录和 `orch/` 分支会列出来并保留，避免换一个状态目录时把还没采纳的赛马结果删掉：

```bash
orch gc
orch gc --repo ~/src/my-app
orch gc --yes
```

采纳某次运行（把隔离分支合并进仓库当前分支）：

```bash
orch adopt TASK_ID RUN_ID
```

主工作区有未提交改动时会拒绝采纳，避免盖掉你的文件。同一个任务已经采纳过之后，再采纳会被拒绝，不会重复给这个智能体记成功。

## 路由怎么工作

1. **打标签。** 先用关键词和附件类型：截图、图片、视频会标成需要看图；「重构 / 多文件」是难题；「单元测试」偏容易；「便宜 / 省钱」会压低贵的智能体。可选的第二步是廉价模型分类（配置里 `classifier: llm`），它必须吐出 JSON：`type`、`difficulty`、`language`、`needs_vision`、`cost_sensitive`。分类失败就用规则的结果，不会卡住。
2. **丢掉不能用的。** 没找到程序、没登录、没有 `DEEPSEEK_API_KEY`、图形发送没打开、或者还在额度冷却里的，都不参与打分。`orch agents` 对冷却中的人显示不可用，并写明恢复时间。
3. **打分。** 排序用 `技能 × 抽样 − 成本 − 延迟 − 队列 − 图形通道惩罚`。抽样来自这个任务类型上的汤普森采样（Beta(1,1) 起步），所以同一次任务两次决定的名次可能不同。说明文字和面板上显示的是**后验均值**和**已经观察了几次**，不是那一次摇摆的抽样。把 `defaults.explore` 设成 `false` 就直接用均值排序，结果可以复现。图形通道有一点惩罚，所以命令行和图形界面差不多时优先命令行。
4. **失败就换下一个。** 超时或崩溃会在同一个人身上重试一次，然后再换。登录问题和缺密钥不重试。额度类错误会让这个智能体冷却一段时间（默认 15 分钟）。取消任务时状态是 `cancelled`（已取消），不会写成失败。
5. **学习。** 每个「智能体 × 任务类型」是一条臂。测试跑了并且通过，记一次成功；没通过记一次失败。你点「采纳」再记一次成功。记在 SQLite 里，下次打分会用到。

diff 和测试都是调度器自己在 worktree 里取的，不听智能体自述。每个运行的分支是 `orch/<任务>/<智能体>`，目录在 `<仓库>/.orchestrator/wt/`。调度器会把 `.orchestrator/` 写进这个仓库的 `.git/info/exclude`，不改你的 `.gitignore`。

没有文件改动的运行（包括进程成功、失败、超时）以及取消的运行，都不会标成可采纳，隔离目录和分支会马上删掉，面板上也不出现「采纳」。有 diff、还可能被采纳的会留下。采纳成功之后，这个任务剩下的隔离目录也会清掉。`orch gc` 只处理当前这份历史里已经确认可以丢弃的记录，而且默认只预览，加 `--yes` 才删除。历史里没有的目录一律保留。

流水线按三项技能派人：`plan` 写方案，任务类型对应的技能写代码，`review` 做审查。只有两个人时也会跑完这三步，审查复用更适合审查的那一个（常常就是写方案的人）。测试跑了但全没过、而且没有任何代码改动时，任务记为失败，而不是完成。

## 演示用的假智能体

现在通常只有 Codex 能真跑，赛马和流水线不容易在机器上看到。配置里可以加一个或多个脚本：脚本在隔离目录里执行，标准输入和环境变量 `ORCH_PROMPT` 是任务，退出码 0 算成功，标准输出当作回复。脚本要可执行。

```yaml
mocks:
  - name: mock-a
    display_name: 演示甲
    script: /path/to/mock-a.sh
    cost: 0.05
    speed: 0.9
    skills:
      default: 0.8
      feature: 0.85
      review: 0.4
      test: 0.7
  - name: mock-b
    display_name: 演示乙
    script: /path/to/mock-b.sh
    cost: 0.05
    speed: 0.9
    skills:
      default: 0.75
      feature: 0.7
      review: 0.9
      test: 0.6
```

然后 `orch run "实现一个小函数" --repo ~/src/my-app --strategy race --test "pytest -q"` 就会让这两个脚本同时做，再用测试结果分先后。`script` 为空的不会注册。

## 登录

这些登录只能你自己做，调度器不会代填密钥，也不会把密钥写进仓库。

**Codex**（已经能用）

```bash
/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex login status
```

应显示已用 ChatGPT 登录。调用时不要依赖默认模型。

**Antigravity CLI**（还没登录）

```bash
/Applications/Gemini.app/Contents/Helpers/agy
```

按它打印的链接在浏览器里完成 Google 登录。`orch agents` 会跑 `agy models` 来判断，未登录时不会消耗额度。图形界面的 Gemini 应用已经在用，和 CLI 登录不是一回事。

**Claude Code**（CLI 未登录）

```bash
"$HOME/Library/Application Support/Claude/claude-code/"*/*/claude.app/Contents/MacOS/claude auth status
```

`loggedIn` 为 false 时路由器会跳过。用同一个二进制走它自己的登录流程。

**DeepSeek**（缺 API key）

桌面版是账号登录，无界面模式要的是另一个东西：环境变量 `DEEPSEEK_API_KEY`。不要把 key 写进 yaml。

```bash
export DEEPSEEK_API_KEY="你的 key"
orch agents
```

没这个变量时会显示「缺少 DEEPSEEK_API_KEY」，不会去读 `~/.dsh/.credentials.yaml`。

**MiniMax**

没有能下任务的 CLI。下一版可以按 Antigravity 那个图形适配器的形状补上发送；输入框文案是「输入消息...」。

## 图形界面

AI Stage 在 `127.0.0.1:8766` 收图形任务，一次只做一个。流程是：取消隐藏并放到前台，等大约 3 秒（应用被隐藏时 Electron 的辅助功能树是空的），找到 Antigravity 的 `AXComboBox`「Message input」，把任务放进剪贴板再粘贴，然后把原来的剪贴板放回去，最后按发送或回车。完成与否看 `~/.gemini/antigravity/conversation_summaries.db` 的 `status` / `not_fully_idle`，读不到时退回会话文件的修改时间。能从界面上拿到最后一段回复的话会带回面板；对话正文在库里是 protobuf，不从那里读。

**安全：** 发送默认关闭。在「任务调度」面板里填写目标工作区并打开「允许发送」之后才会发。工作区必须是仓库目录（或它的上级），因为隔离目录在仓库里面。试运行只定位输入框，不粘贴、不发送。调度器不会往别的项目里打字。命令行同样可以试运行：`orch gui-dryrun antigravity`（AI Stage 要开着）。

重新安装 ad-hoc 签名的 AI Stage 之后，系统会忘掉辅助功能授权，需要在「系统设置 → 隐私与安全性 → 辅助功能」里再允许一次，否则定位和发送都会失败。

## 和 AI Stage 面板

打开 AI Stage，或打开「任务调度」，如果 `127.0.0.1:8765` 没有在应答，应用会自己拉起 `orch serve`。已经有一个在跑就不会再起第二个。这个子进程崩溃后会按 1、2、4、8、16、30 秒退避重启。应用退出时只结束自己拉起的那个进程。标准输出和错误写到 `~/Library/Logs/AIStage/orch.log`。面板上能看到「启动中 / 运行中 / 未找到 orch」，以及「重启调度核心」。

也可以自己开着服务，面板会直接连上去：

```bash
orch serve
```

面板上可以提交任务和仓库、看路由理由、看每个人的进度、并排比较 diff 行数和测试是否通过，再点「采纳」。采纳会合并对应分支，并给这个智能体记一次成功。没有 diff 的运行没有「采纳」。

面板用轮询拉状态。服务本身同时提供 SSE：`GET /tasks/<id>/events`，请求头 `X-Orch-Token` 的值在支持目录的 `orchestrator.token` 里。除了 `GET /health`，其他接口都要这个头。

## 测试

```bash
cd orchestrator
python3 -m pytest
```

路由、汤普森采样和 git worktree 都有单元测试，在 Linux 上跑，不需要那些 Mac 上的 CLI。真正的 Codex 执行、图形适配器和辅助功能授权，只能在你的 Mac 上验。
