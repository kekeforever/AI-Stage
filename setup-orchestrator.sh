#!/bin/bash
# Create orchestrator/.venv with Homebrew's Python 3.12 and install the scheduler.
# AI Stage looks for ~/Applications/AI-Stage-github/orchestrator/.venv/bin/orch by default.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
VENV="${ROOT}/orchestrator/.venv"

if ! command -v brew >/dev/null 2>&1; then
  echo "未找到 Homebrew。请先安装 Homebrew，然后执行: brew install python@3.12" >&2
  exit 1
fi

PREFIX="$(brew --prefix python@3.12 2>/dev/null || true)"
PY="${PREFIX}/bin/python3.12"
if [[ ! -x "$PY" ]]; then
  echo "未找到 Homebrew 的 python3.12。" >&2
  echo "请先执行: brew install python@3.12" >&2
  echo "装好后再运行 ./setup-orchestrator.sh" >&2
  exit 1
fi

echo "使用 ${PY} 创建虚拟环境 ${VENV}"
"$PY" -m venv "$VENV"
"${VENV}/bin/python" -m pip install --upgrade pip
"${VENV}/bin/python" -m pip install -e "${ROOT}/orchestrator"
echo "已安装 ${VENV}/bin/orch"
echo "打开 AI Stage 的「任务调度」会自动启动它。也可以编译时加上 SETUP_ORCH=1 ./build-app.sh。"
