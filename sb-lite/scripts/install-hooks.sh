#!/usr/bin/env bash
# 一次性启用仓库内的 Git 钩子（每台机器 clone 后跑一次）
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
cd "$root"

git config core.hooksPath .githooks
chmod +x .githooks/* 2>/dev/null || true

echo "已启用钩子目录：core.hooksPath = .githooks"
echo "钩子清单："
ls -1 .githooks
echo
echo "验证：随便改个文件后执行 git commit，再 git push --dry-run"
