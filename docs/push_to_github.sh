#!/usr/bin/env bash
# 一键推送到 GitHub 并自动触发 CI 构建（Git Bash / macOS 终端均可运行）
# 首次运行会弹出 GitHub 登录窗口；也可先设置环境变量 GITHUB_TOKEN
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OWNER="lxtsoft"
REPO="lxtsoft-scanner"
REMOTE="https://github.com/${OWNER}/${REPO}.git"

git remote set-url origin "$REMOTE" >/dev/null 2>&1 || git remote add origin "$REMOTE"
git branch -M main

if [ -n "${GITHUB_TOKEN:-}" ]; then
  PUSH_URL="https://x-access-token:${GITHUB_TOKEN}@github.com/${OWNER}/${REPO}.git"
else
  PUSH_URL="$REMOTE"
fi

echo "推送到 ${REMOTE}（main 分支）..."
git push "$PUSH_URL" main:main
echo "完成。打开 ${REMOTE}/actions 查看云端构建进度。"
