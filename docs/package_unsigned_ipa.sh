#!/usr/bin/env bash
# 将 xcodebuild 产出的未签名 .app 打包为可供 Sideloadly 重签的未签名 IPA
# 用法：在 GitHub Actions 的 macOS runner 或本机 macOS 上运行
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Build/Products/Release-iphoneos/LXTsoft全能扫描.app"
OUT_DIR="$ROOT/artifacts"
IPA="$OUT_DIR/LXTsoftScan-unsigned.ipa"

if [ ! -d "$APP" ]; then
  echo "ERROR: 未找到构建产物：$APP" >&2
  echo "请先执行 xcodebuild 构建步骤。" >&2
  exit 1
fi

echo "校验 App 元信息："
/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist"
/usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "$APP/Info.plist"
/usr/libexec/PlistBuddy -c "Print :MinimumOSVersion" "$APP/Info.plist"

mkdir -p "$OUT_DIR"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"

# 清除签名资源，确保交付的是未签名 IPA
find "$STAGE/Payload" -name "embedded.mobileprovision" -delete
find "$STAGE/Payload" -name "_CodeSignature" -type d -prune -exec rm -rf {} +

(cd "$STAGE" && zip -qry "$IPA" Payload)
echo "OK: $IPA ($(du -h "$IPA" | cut -f1))"
