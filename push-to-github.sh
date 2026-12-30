#!/bin/bash
# 用法：先创建空仓库，再执行 ./push-to-github.sh https://github.com/<你的用户名>/PhotoBridgeiOS.git
# 推送后 GitHub Actions 会自动用 xcode-27 镜像编译 iOS 27 应用。
set -euo pipefail
REPO_URL="${1:?请传入 GitHub 仓库地址，例如 https://github.com/username/PhotoBridgeiOS.git}"
cd "$(dirname "$0")"

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git init -b main
fi

if [ -z "$(git config --get user.name)" ]; then
  git config user.name "PhotoBridge"
fi
if [ -z "$(git config --get user.email)" ]; then
  git config user.email "564566640@qq.com"
fi

git add .
git commit -m "Add PhotoBridge iOS 27 LAN Photos API app with xcode-27 CI" || true
git branch -M main
git remote remove origin 2>/dev/null || true
git remote add origin "$REPO_URL"
git push -u origin main
echo "推送完成，打开 $REPO_URL/actions 查看云端编译进度。"
