#!/bin/bash
# 卸载 phone-control
# 用法: bash uninstall.sh

PLIST_PATH="$HOME/Library/LaunchAgents/com.meteor.phone-control.plist"

echo "🗑️  卸载 phone-control-mac"
echo ""

# 停止服务
if [ -f "$PLIST_PATH" ]; then
    echo "⏹️  停止 launchd 服务..."
    launchctl unload "$PLIST_PATH" 2>/dev/null || true
    rm -f "$PLIST_PATH"
    echo "   ✅ 服务已卸载"
fi

# 停止 token 刷新
if [ -f /tmp/phone-control-refresh.pid ]; then
    pid=$(cat /tmp/phone-control-refresh.pid)
    kill "$pid" 2>/dev/null || true
    rm -f /tmp/phone-control-refresh.pid
    echo "   ✅ Token 刷新进程已停止"
fi

# 停止 AoE
aoe stop 2>/dev/null || true

# 删除脚本
if [ -f "$HOME/phone-control.sh" ]; then
    rm -f "$HOME/phone-control.sh"
    echo "   ✅ 脚本已删除"
fi

echo ""
echo "💡 授权记录保留在 ~/.claude-phone-control/license.json（试用记录不随卸载清除）；"
echo "   如已激活且要释放设备名额，请先运行 bash ~/phone-control.sh deactivate 解绑再卸载。"
echo ""
echo "🎉 卸载完成"
