#!/bin/bash
# 一键安装 phone-control 到系统
# 用法: bash install.sh

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_PATH="$HOME/phone-control.sh"
PLIST_NAME="com.meteor.phone-control.plist"
PLIST_PATH="$HOME/Library/LaunchAgents/$PLIST_NAME"

echo "📦 安装 phone-control-mac"
echo ""

# 1. 复制脚本
echo "📄 安装脚本到 $INSTALL_PATH ..."
cp "$SCRIPT_DIR/phone-control.sh" "$INSTALL_PATH"
chmod +x "$INSTALL_PATH"
echo "   ✅ 已安装"

# 2. 生成 plist（用实际路径替换）
echo "📄 生成 launchd plist ..."
mkdir -p "$HOME/Library/LaunchAgents"
sed "s|/Users/meteor/phone-control.sh|$INSTALL_PATH|g" \
    "$SCRIPT_DIR/$PLIST_NAME" > "$PLIST_PATH"
echo "   ✅ 已安装到 $PLIST_PATH"

# 3. 加载服务
echo "🔧 加载 launchd 服务 ..."
launchctl unload "$PLIST_PATH" 2>/dev/null || true
launchctl load "$PLIST_PATH"
echo "   ✅ 服务已加载，下次登录自动启动"

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  🎉 安装完成！"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""
echo "  手动启动:   bash $INSTALL_PATH"
echo "  查看状态:   bash $INSTALL_PATH status"
echo "  停止服务:   bash $INSTALL_PATH stop"
echo "  重启服务:   bash $INSTALL_PATH restart"
echo ""
echo "  试用/激活:  首次运行 start 自动开始 7 天免费试用；到期后 start/restart 锁定，配置保留"
echo "  输入激活码: bash $INSTALL_PATH activate <激活码>"
echo "  查看授权:   bash $INSTALL_PATH license-status"
echo "  解绑本机:   bash $INSTALL_PATH deactivate"
echo "  卸载:       bash $(dirname "$0")/uninstall.sh"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
