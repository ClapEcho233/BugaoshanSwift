#!/bin/bash
# 主页五个时段截图：第一节课前 / 某节课上 / 下课时 / 最后一节课上 / 最后一节课后。
# 用 Debug 构建的模拟场景（HomeMockScenario，固定课表 + 固定时刻，不写数据库），
# 每次改主页后跑一遍把图给用户核对。前提：先用 Xcode（xcode_RunProject）把当前代码装到已启动的模拟器。
# 用法：scripts/home_screenshots.sh <输出目录>
set -euo pipefail

OUT="${1:?用法: $0 <输出目录>}"
BUNDLE=io.github.ClapEcho233.BugaoshanSwift
DELAY="${HOME_SHOT_DELAY:-4}"
mkdir -p "$OUT"

for scenario in before during break last after; do
  xcrun simctl terminate booted "$BUNDLE" >/dev/null 2>&1 || true
  xcrun simctl launch booted "$BUNDLE" -HomeMockScenario "$scenario" >/dev/null
  sleep "$DELAY"
  xcrun simctl io booted screenshot "$OUT/home-$scenario.png" >/dev/null 2>&1
  echo "$OUT/home-$scenario.png"
done

# 恢复正常启动（不带模拟参数）
xcrun simctl terminate booted "$BUNDLE" >/dev/null 2>&1 || true
xcrun simctl launch booted "$BUNDLE" >/dev/null
