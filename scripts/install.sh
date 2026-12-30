#!/bin/bash
# 构建正式版并装到「应用程序」。用法：bash scripts/install.sh
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen -q
source scripts/signing.sh
LOG=build/release.log; mkdir -p build
if ! xcodebuild -project AppIndex.xcodeproj -scheme AppIndex -configuration Release -derivedDataPath build/dd ${SIGNING[@]+"${SIGNING[@]}"} build > "$LOG" 2>&1; then
  grep -E 'error:' "$LOG" | sort -u; echo "构建失败，完整日志见 ${LOG}"; exit 1
fi
APP="build/dd/Build/Products/Release/索引.app"
codesign --verify --strict "$APP"
if pgrep -f "/Applications/索引.app/Contents/MacOS/" > /dev/null; then echo "索引正在运行，请先退出再安装"; exit 1; fi
rm -rf "/Applications/索引.app"
ditto "$APP" "/Applications/索引.app"
echo "已安装到 /Applications/索引.app"
