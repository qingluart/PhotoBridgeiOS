#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$(xcrun --show-sdk-path)"
OUT="$ROOT/MacValidation/PhotoBridge-MacValidation"

# 仅用本机 CommandLineTools 编译共享核心 + macOS 联调入口，验证语法、类型与 HTTP 全链路。
swiftc -swift-version 5 \
  -target "$(uname -m)-apple-macosx15.0" \
  -sdk "$SDK" \
  -O \
  "$ROOT"/Shared/*.swift \
  "$ROOT/MacValidation/main.swift" \
  -o "$OUT"

echo "BUILD OK: $OUT"
