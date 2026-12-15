#!/usr/bin/env bash
set -euo pipefail
LABEL="io.github.maoyo42.fangauge.helper"
sudo -v
sudo launchctl bootout "system/$LABEL" 2>/dev/null || true
sudo launchctl disable "system/$LABEL" 2>/dev/null || true
sudo rm -f "/Library/LaunchDaemons/${LABEL}.plist" "/Library/PrivilegedHelperTools/${LABEL}" "/var/run/${LABEL}.sock"
echo "✅ 已卸载调速助手，风扇恢复 macOS 系统自动控温。"
