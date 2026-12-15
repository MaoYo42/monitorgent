#!/usr/bin/env bash
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
HELPER_SRC="$APP_DIR/Helpers/MGFanHelper"
[ -x "$HELPER_SRC" ] || HELPER_SRC="/Applications/MonitorGent.app/Contents/Helpers/MGFanHelper"

LABEL="io.github.maoyo42.fangauge.helper"
HELPER_DST="/Library/PrivilegedHelperTools/${LABEL}"
PLIST_DST="/Library/LaunchDaemons/${LABEL}.plist"
OWNER_UID="$(id -u)"

echo "============================================================"
echo "  安装 MonitorGent 可选风扇调速看门狗助手 (MGFanHelper)"
echo "============================================================"
echo "  - 仅接受 UID=$OWNER_UID 的本地 Unix Socket 指令"
echo "  - 内置 35 秒心跳看门狗 & >=96°C 高温自动交还系统控温"
echo ""

if [ ! -x "$HELPER_SRC" ]; then
  echo "[ERROR] 未找到 MGFanHelper 二进制，请先运行 ./build.sh 构建。"
  exit 1
fi

sudo -v
sudo launchctl bootout "system/$LABEL" 2>/dev/null || true
sudo mkdir -p /Library/PrivilegedHelperTools
sudo cp "$HELPER_SRC" "$HELPER_DST"
sudo chown root:wheel "$HELPER_DST"
sudo chmod 755 "$HELPER_DST"

sudo tee "$PLIST_DST" >/dev/null <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>${LABEL}</string>
	<key>ProgramArguments</key>
	<array>
		<string>${HELPER_DST}</string>
		<string>--owner-uid</string>
		<string>${OWNER_UID}</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
</dict>
</plist>
PLIST

sudo chown root:wheel "$PLIST_DST"
sudo chmod 644 "$PLIST_DST"
sudo launchctl enable "system/$LABEL" 2>/dev/null || true
sudo launchctl bootstrap system "$PLIST_DST"
sleep 1
ls -la "/var/run/${LABEL}.sock"
echo "✅ 安装完成！现在回到 MonitorGent「风扇」页即可切换手动定速与温控曲线。"
