#!/bin/bash
# 发布新版：构建、公证、打包并上传到 GitHub Releases。
# 用法：先改 project.yml 里的 MARKETING_VERSION 和 CHANGELOG.md，提交并推送，再运行 bash scripts/release.sh
# 加 --dry-run 只做到打包，不上传。公证凭据名可用环境变量 NOTARY_PROFILE 指定。
set -euo pipefail
cd "$(dirname "$0")/.."
NOTARY_PROFILE=${NOTARY_PROFILE:-notary}
REPO=TgolMsk/AppIndex
DRY=${1:-}
VERSION=$(sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)
TAG="v${VERSION}"
OUT=build/release; rm -rf "$OUT"; mkdir -p "$OUT"

NOTES=$(awk -v v="## ${VERSION}" '$0==v{on=1;next} /^## /{on=0} on' CHANGELOG.md)
[ -n "$(echo "$NOTES" | tr -d '[:space:]')" ] || { echo "CHANGELOG.md 里没有 ${VERSION} 的说明"; exit 1; }
if [ "$DRY" != "--dry-run" ]; then
  [ -z "$(git status --porcelain)" ] || { echo "还有没提交的改动"; exit 1; }
  git fetch -q origin
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "本地和 GitHub 上的 main 不一致，先推送"; exit 1; }
  if gh release view "$TAG" -R "$REPO" > /dev/null 2>&1; then echo "${TAG} 已经发布过了"; exit 1; fi
fi

source scripts/signing.sh
[ -n "$IDENTITY" ] || { echo "没有 Developer ID 证书，不能发布"; exit 1; }
xcodegen -q
echo "构建 ${VERSION}（Apple 芯片和 Intel 通用）"
if ! xcodebuild -project AppIndex.xcodeproj -scheme AppIndex -configuration Release -derivedDataPath build/dd-release \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD 2>/dev/null || echo 1)" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS="--timestamp" "${SIGNING[@]}" build > "$OUT/build.log" 2>&1; then
  grep -E 'error:' "$OUT/build.log" | sort -u; exit 1
fi
APP="$OUT/索引.app"
ditto "build/dd-release/Build/Products/Release/索引.app" "$APP"
codesign --verify --deep --strict "$APP"

echo "送苹果公证"
ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 30m > "$OUT/notary.log" 2>&1 || { cat "$OUT/notary.log"; exit 1; }
grep -q "status: Accepted" "$OUT/notary.log" || { cat "$OUT/notary.log"; exit 1; }
xcrun stapler staple -q "$APP"
spctl --assess --type execute "$APP"
ZIP="$OUT/AppIndex-${VERSION}.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "已打包 ${ZIP}"

if [ "$DRY" = "--dry-run" ]; then exit 0; fi
echo "$NOTES" > "$OUT/notes.md"
gh release create "$TAG" "$ZIP" -R "$REPO" --title "索引 ${VERSION}" --notes-file "$OUT/notes.md" --target "$(git rev-parse HEAD)"
