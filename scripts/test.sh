#!/bin/bash
# Runs unit tests, optional real-fixture extended tests, smoke test and UI self-test.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "==> swift test"
swift test

if [ -d /tmp/dec_cache ]; then
  echo "==> extended real-data tests (/tmp/dec_cache present)"
  WECHAT_STICKERS_EXTENDED_TESTS=1 swift test --filter ExtendedRealDataTests
else
  echo "==> skipping extended real-data tests (/tmp/dec_cache not present)"
fi

echo "==> swift build"
swift build

echo "==> smoke test"
.build/debug/WeChatStickers --smoke-test

echo "==> UI self-test"
.build/debug/WeChatStickers --ui-selftest

echo "==> all tests passed"
