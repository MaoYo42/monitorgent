#!/bin/bash
# 一键构建 MonitorGent.app
#
#   ./build.sh              编译 + 组装 bundle
#   ./build.sh --selftest   编译后直接跑命令行自检（不开窗口）
set -euo pipefail
cd "$(dirname "$0")"

APP="MonitorGent.app"
SDK="$(xcrun --show-sdk-path)"
# 下面这个证书名是作者本机的自签证书；你的机器上没有它时会自动回退 ad-hoc。
# 想用固定身份：export MONSIGN_ID="你自己的证书名"
SIGN_ID="${MONSIGN_ID:-AgentDeck Local Signing}"

echo "== 清理 =="
# 原地覆盖，不 rm -rf 整个 bundle：安全删除机制会把删掉的 app 挪进废纸篓留残影
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers" build

echo "== 编译 =="
clang -fobjc-arc -O2 -Wall \
      -Wno-deprecated-declarations \
      -mmacosx-version-min=13.0 \
      -isysroot "$SDK" \
      -framework Cocoa \
      -framework IOKit \
      -framework CoreFoundation \
      -framework QuartzCore \
      -framework ServiceManagement \
      -framework CoreWLAN \
      -framework UserNotifications \
      -lsqlite3 \
      src/*.m \
      -o build/MonitorGent
echo "   build/MonitorGent"

clang -fobjc-arc -O2 -Wall \
      -mmacosx-version-min=13.0 \
      -isysroot "$SDK" \
      -framework Foundation \
      -framework IOKit \
      helper/MGFanHelper.m \
      -o build/MGFanHelper
echo "   build/MGFanHelper"

echo "== 组装 bundle =="
cp build/MonitorGent "$APP/Contents/MacOS/MonitorGent"
cp build/MGFanHelper "$APP/Contents/Helpers/MGFanHelper"
cp helper/install_fan_helper.command "$APP/Contents/Resources/install_fan_helper.command"
cp helper/uninstall_fan_helper.command "$APP/Contents/Resources/uninstall_fan_helper.command"
chmod +x "$APP/Contents/Helpers/MGFanHelper" "$APP/Contents/Resources/install_fan_helper.command" "$APP/Contents/Resources/uninstall_fan_helper.command"
cp Resources/Info.plist "$APP/Contents/Info.plist"

if [ ! -f Resources/AppIcon.icns ]; then
    echo "   图标缺失，正在生成…"
    python3 tools/make-icon.py >/dev/null
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

chmod +x "$APP/Contents/MacOS/MonitorGent"

echo "== 签名 =="
if security find-identity -v -p codesigning 2>/dev/null | grep -qF "$SIGN_ID"; then
    codesign --force --deep --sign "$SIGN_ID" "$APP"
    echo "   身份: ${SIGN_ID}"
else
    codesign --force --deep --sign - "$APP" 2>/dev/null || echo "   (ad-hoc 签名跳过)"
    echo "   ad-hoc 签名（本机自用足够；分发需要开发者证书 + 公证）"
fi

echo "== 完成: $(pwd)/$APP =="

if [ "${1:-}" = "--selftest" ]; then
    echo
    echo "== 自检 =="
    ./build/MonitorGent --selftest
fi
