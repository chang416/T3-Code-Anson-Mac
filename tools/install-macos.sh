#!/bin/zsh
# 安裝自編版 T3 Code macOS App（會關閉正在執行的 T3 Code 並備份舊版，請先存好對話再執行）
# 用法：zsh tools/install-macos.sh
# 可選環境變數：
#   T3_BUILD_DIR     建置輸出目錄的父層（預設 $HOME/.local/share/t3-build）
#   T3_APP_NAME      安裝到 /Applications 的 App 名稱（預設 T3 Code Anson.app）
#   T3_BASE_VERSION  若有跑 t3-update-watch，可指定新版對應的官方基底版本（例：v0.1.14）
set -euo pipefail

BUILD="${T3_BUILD_DIR:-$HOME/.local/share/t3-build}"
ARCH="$(uname -m)"
OUT_SUBDIR="mac-${ARCH}"
NEW_APP="$(/bin/ls -d "$BUILD"/out/"$OUT_SUBDIR"/*.app 2>/dev/null | head -1 || true)"
if [[ -z "$NEW_APP" ]]; then
  NEW_APP="$(/bin/ls -d "$BUILD"/out/mac*/*.app 2>/dev/null | head -1 || true)"
fi
APP_NAME="${T3_APP_NAME:-T3 Code Anson.app}"
TARGET="/Applications/$APP_NAME"
STAMP="$(date +%Y%m%d-%H%M)"

if [[ -z "$NEW_APP" || ! -d "$NEW_APP" ]]; then
  echo "找不到新建好的 App（$BUILD/out/mac*/*.app），請先建置。" >&2
  exit 1
fi

echo "新版：$NEW_APP"
echo "目標：$TARGET"
echo "會先關掉 T3，舊版備份到 $BUILD/backup-$STAMP/"
read -r "?按 Enter 繼續，Ctrl+C 取消 "

osascript -e 'tell application id "com.t3tools.t3code" to quit' 2>/dev/null || true
for _ in {1..30}; do
  pgrep -f "$TARGET/Contents/MacOS/" >/dev/null || break
  sleep 1
done
if pgrep -f "$TARGET/Contents/MacOS/" >/dev/null; then
  echo "T3 還沒關掉，請手動結束 T3 後再執行一次。" >&2
  exit 1
fi

mkdir -p "$BUILD/backup-$STAMP"
[[ -d "$TARGET" ]] && mv "$TARGET" "$BUILD/backup-$STAMP/"
ditto "$NEW_APP" "$TARGET"
xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true

WATCH_STATE="${T3_WATCH_STATE:-$HOME/.local/share/t3-update-watch}"
if [[ -n "${T3_BASE_VERSION:-}" && -d "$WATCH_STATE" ]]; then
  echo "$T3_BASE_VERSION" > "$WATCH_STATE/base-version"
fi

open "$TARGET"
echo "完成。舊版在 $BUILD/backup-$STAMP/，有問題把它搬回 /Applications 即可還原。"
