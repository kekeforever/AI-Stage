#!/bin/bash
# Build AI Stage.app with Swift Package Manager.
# Signs with the "AI Stage Local" identity when that certificate is in the
# login keychain. Otherwise signs ad hoc and tells you about
# ./make-signing-identity.sh.
# Usage:
#   ./build-app.sh            # build and copy to /Applications
#   INSTALL=0 ./build-app.sh  # build only, leave the bundle in build/
#   SETUP_ORCH=1 ./build-app.sh  # also create orchestrator/.venv (Homebrew python3.12)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "build-app.sh 需要在 macOS 上运行。核心逻辑可在本机执行 swift test。" >&2
  exit 1
fi

if ! command -v swift >/dev/null 2>&1; then
  echo "未找到 swift。请先安装 Xcode 或 Swift 工具链。" >&2
  exit 1
fi

echo "正在以 release 模式编译…"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="${BIN_DIR}/AIStageApp"
if [[ ! -x "$BIN" ]]; then
  echo "未找到可执行文件: $BIN" >&2
  exit 1
fi

APP_NAME="AI Stage"
APP="${ROOT}/build/${APP_NAME}.app"
rm -rf "$APP"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "$BIN" "${APP}/Contents/MacOS/AIStage"
chmod +x "${APP}/Contents/MacOS/AIStage"
cp "${ROOT}/packaging/Info.plist" "${APP}/Contents/Info.plist"
printf 'APPL????' > "${APP}/Contents/PkgInfo"

if [[ -f "${ROOT}/packaging/AppIcon.icns" ]]; then
  cp "${ROOT}/packaging/AppIcon.icns" "${APP}/Contents/Resources/AppIcon.icns"
fi

shopt -s nullglob
for bundle in "${BIN_DIR}"/*.bundle; do
  cp -R "$bundle" "${APP}/Contents/Resources/"
done

SIGN_ID=""
if security find-identity -v -p codesigning 2>/dev/null | grep -F '"AI Stage Local"' >/dev/null; then
  SIGN_ID="AI Stage Local"
fi

if [[ -n "$SIGN_ID" ]]; then
  echo "正在用「${SIGN_ID}」签名…"
  codesign --force --deep --sign "$SIGN_ID" "$APP"
else
  echo "未找到代码签名身份「AI Stage Local」，这次改用 ad-hoc 签名。"
  echo "ad-hoc 每次重装都会变成新应用，辅助功能授权会丢。"
  echo "要固定授权，先运行 ./make-signing-identity.sh，再重新 ./build-app.sh。"
  codesign --force --deep --sign - "$APP"
fi
codesign --verify --verbose=2 "$APP"

echo "已生成 ${APP}"

if [[ "${SETUP_ORCH:-0}" == "1" ]]; then
  "${ROOT}/setup-orchestrator.sh"
fi

if [[ "${INSTALL:-1}" == "1" ]]; then
  DEST="/Applications/${APP_NAME}.app"
  if rm -rf "$DEST" && cp -R "$APP" "$DEST"; then
    echo "已安装到 ${DEST}"
    echo "首次打开后，请在系统设置 → 隐私与安全性 → 辅助功能中允许 AI Stage。"
  else
    echo "无法写入 ${DEST}。应用包已留在 ${APP}" >&2
    echo "可以执行: sudo cp -R \"${APP}\" /Applications/" >&2
    exit 1
  fi
fi
