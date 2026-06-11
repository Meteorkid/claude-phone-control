#!/bin/bash
# 手机远程控制 Mac - 一键启动脚本
# 用法: bash ~/phone-control.sh [start|stop|status|restart]
#
# 子命令：
#   start    启动服务（默认）+ 后台 token 自动刷新
#   stop     停止 AoE daemon + token 刷新进程
#   status   显示当前状态
#   restart  先 stop 再 start

PASSPHRASE="599975"
TOKEN_REFRESH_PID_FILE="/tmp/phone-control-refresh.pid"

# ── 工具函数 ──────────────────────────────────────────

# 等待 Tailscale 连接
ensure_tailscale() {
    # 检查是否已连接（最常见情况，直接跳过）
    if tailscale status 2>/dev/null | grep -q "100\."; then
        echo "✅ Tailscale 已连接"
        return 0
    fi

    # 检查 Tailscale 是否已安装
    if ! command -v tailscale > /dev/null 2>&1 && [ ! -d "/Applications/Tailscale.app" ]; then
        echo "❌ Tailscale 未安装"
        echo "   下载地址：https://tailscale.com/download"
        return 1
    fi

    # 没连接，尝试启动 Tailscale
    if ! pgrep -f "Tailscale" > /dev/null 2>&1; then
        echo "📡 启动 Tailscale..."
        open -a Tailscale 2>/dev/null || open -a "Tailscale.app" 2>/dev/null
        sleep 5
    fi

    # 等待连接（最多 30 秒，每 2 秒检查一次）
    echo "⏳ 等待 Tailscale 连接..."
    for i in $(seq 1 15); do
        if tailscale status 2>/dev/null | grep -q "100\."; then
            echo "✅ Tailscale 已连接"
            return 0
        fi
        sleep 2
    done

    # 最后尝试一次：检查是否在登录项里但还没启动
    echo "🔄 尝试强制启动 Tailscale..."
    open -a Tailscale 2>/dev/null
    sleep 5
    if tailscale status 2>/dev/null | grep -q "100\."; then
        echo "✅ Tailscale 已连接"
        return 0
    fi

    echo "❌ Tailscale 连接超时（30秒）"
    echo "   请检查："
    echo "   1. Tailscale 是否已安装：ls /Applications/ | grep -i tailscale"
    echo "   2. 是否需要登录：打开 Tailscale app 手动登录"
    echo "   3. 菜单栏是否显示 Tailscale 图标"
    return 1
}

# 启动 AoE daemon（如果未运行）
ensure_aoe_daemon() {
    local aoe_status
    aoe_status=$(aoe serve --status 2>&1 || true)

    # 检查是否已运行
    if echo "$aoe_status" | grep -q "Daemon: running"; then
        echo "✅ AoE daemon 已在运行"
        return 0
    fi

    echo "🔧 启动 AoE daemon..."
    aoe serve --remote --passphrase "$PASSPHRASE" --daemon 2>&1 &
    sleep 3

    aoe_status=$(aoe serve --status 2>&1 || true)
    if echo "$aoe_status" | grep -q "Daemon: running"; then
        echo "✅ AoE daemon 已启动"
        return 0
    else
        echo "❌ AoE daemon 启动失败，请手动运行:"
        echo "   aoe serve --remote --passphrase \"$PASSPHRASE\" --daemon"
        return 1
    fi
}

# 提取远程 URL
get_remote_url() {
    local aoe_status
    aoe_status=$(aoe serve --status 2>&1 || true)
    local url
    url=$(echo "$aoe_status" | grep -oiE 'https://[^ ]+token=[a-fA-F0-9]+' | head -1)
    if [ -z "$url" ]; then
        url=$(echo "$aoe_status" | grep -oE 'https://[^ ]*\.ts\.net[^ ]*' | head -1)
    fi
    echo "$url"
}

# 显示连接信息（URL + 二维码 + 密码）
show_connection_info() {
    local url
    url=$(get_remote_url)

    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  ✅ 服务已启动！"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    echo "📱 手机扫码或点击链接："
    echo ""

    if command -v qrencode > /dev/null 2>&1 && [ -n "$url" ]; then
        qrencode -t UTF8 "$url"
        echo ""
    fi

    if [ -n "$url" ]; then
        echo "🔗 $url"
    else
        echo "⚠️  未自动获取到 URL，请手动查看："
        echo "   aoe status"
    fi

    echo ""
    echo "🔑 密码: $PASSPHRASE"
    echo ""
    echo "📌 使用提示："
    echo "   • 手机浏览器打开链接，输入密码即可"
    echo "   • 建议收藏到主屏幕，下次直接打开"
    echo "   • 关闭页面会话不会中断"
    echo "   • 服务会在后台自动刷新 token"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
}

# 后台 token 自动刷新（每 3.5 小时）
start_token_refresh() {
    # 先清理旧的刷新进程
    stop_token_refresh

    (
        while true; do
            sleep 12600  # 3.5 小时（token 4 小时过期，提前刷新）
            echo "$(date '+%Y-%m-%d %H:%M:%S') 🔄 正在刷新 token..." >> /tmp/phone-control.log
            aoe stop 2>/dev/null || true
            sleep 2
            aoe serve --remote --passphrase "$PASSPHRASE" --daemon &
            sleep 3
            echo "$(date '+%Y-%m-%d %H:%M:%S') ✅ token 已刷新" >> /tmp/phone-control.log
        done
    ) &

    local pid=$!
    echo "$pid" > "$TOKEN_REFRESH_PID_FILE"
    echo "🔄 Token 自动刷新已启动（PID: $pid，每 3.5 小时刷新）"
}

# 停止 token 刷新进程
stop_token_refresh() {
    if [ -f "$TOKEN_REFRESH_PID_FILE" ]; then
        local pid
        pid=$(cat "$TOKEN_REFRESH_PID_FILE")
        if kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null
            echo "⏹️  Token 刷新进程已停止（PID: $pid）"
        fi
        rm -f "$TOKEN_REFRESH_PID_FILE"
    fi
}

# ── 子命令 ────────────────────────────────────────────

cmd_start() {
    echo "🚀 手机远程控制服务启动中..."
    echo ""

    ensure_tailscale || exit 1
    ensure_aoe_daemon || exit 1
    show_connection_info
    start_token_refresh
}

cmd_stop() {
    echo "⏹️  正在停止服务..."
    stop_token_refresh
    aoe stop 2>/dev/null || true
    echo "✅ 服务已停止"
}

cmd_status() {
    echo "📋 手机远程控制状态："
    echo ""
    aoe status 2>&1 || true

    echo ""
    if [ -f "$TOKEN_REFRESH_PID_FILE" ]; then
        local pid
        pid=$(cat "$TOKEN_REFRESH_PID_FILE")
        if kill -0 "$pid" 2>/dev/null; then
            echo "🔄 Token 自动刷新：运行中（PID: $pid）"
        else
            echo "🔄 Token 自动刷新：已停止（进程不存在）"
        fi
    else
        echo "🔄 Token 自动刷新：未启动"
    fi

    echo ""
    local url
    url=$(get_remote_url)
    if [ -n "$url" ]; then
        echo "📱 连接地址："
        echo "   $url"
    else
        echo "⚠️  未获取到连接地址"
    fi
}

cmd_restart() {
    cmd_stop
    sleep 2
    cmd_start
}

# ── 主入口 ────────────────────────────────────────────

case "${1:-start}" in
    start)   cmd_start ;;
    stop)    cmd_stop ;;
    status)  cmd_status ;;
    restart) cmd_restart ;;
    *)
        echo "用法: $0 {start|stop|status|restart}"
        echo ""
        echo "  start    启动服务 + token 自动刷新（默认）"
        echo "  stop     停止所有服务"
        echo "  status   查看当前状态"
        echo "  restart  重启服务"
        exit 1
        ;;
esac
