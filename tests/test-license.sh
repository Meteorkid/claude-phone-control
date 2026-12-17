#!/bin/bash
# macOS Bash 版授权逻辑测试（Linux 上同样可跑）
# 用法: bash tests/test-license.sh
# 全部使用 stub curl，不访问生产授权服务器。

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_ROOT=$(mktemp -d)
export CLAUDE_PHONE_CONTROL_STATE_DIR="$TEST_ROOT/state"
export CLAUDE_PHONE_CONTROL_CURL_BIN="$TEST_ROOT/stub-curl"
export STUB_CALL_LOG="$TEST_ROOT/calls.log"
export STUB_MODE="trial-ok"
# 固定“现在”为 2026-12-17T00:00:00Z
NOW=1797465600
export CLAUDE_PHONE_CONTROL_NOW_EPOCH=$NOW
FAILURES=0
CHECKS=0

assert_eq() {
    CHECKS=$((CHECKS + 1))
    if [ "$1" = "$2" ]; then
        echo "  ✅ $3"
    else
        FAILURES=$((FAILURES + 1))
        echo "  ❌ $3（期望 [$2]，实际 [$1]）"
    fi
}

# stub curl：按 STUB_MODE 返回预设响应，最后一行是 HTTP 状态码（模拟 curl -w）
cat > "$CLAUDE_PHONE_CONTROL_CURL_BIN" <<'STUB'
#!/bin/bash
url="${@: -1}"
echo "$url" >> "$STUB_CALL_LOG"
# 记录请求体供断言
prev=""
for arg in "$@"; do
    if [ "$prev" = "--data" ]; then echo "$arg" >> "$STUB_CALL_LOG.body"; fi
    prev="$arg"
done
expiry_trial=$(date -u -d "@$((CLAUDE_PHONE_CONTROL_NOW_EPOCH + 7 * 86400))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
    || date -u -r $((CLAUDE_PHONE_CONTROL_NOW_EPOCH + 7 * 86400)) +%Y-%m-%dT%H:%M:%SZ)
expiry_paid=$(date -u -d "@$((CLAUDE_PHONE_CONTROL_NOW_EPOCH + 30 * 86400))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
    || date -u -r $((CLAUDE_PHONE_CONTROL_NOW_EPOCH + 30 * 86400)) +%Y-%m-%dT%H:%M:%SZ)
case "$STUB_MODE" in
    offline) exit 7 ;;
    reject) echo '{"message":"本机试用已用完"}'; echo 403 ;;
    trial-ok) echo "{\"lease\":{\"kind\":\"trial\",\"expiresAt\":\"$expiry_trial\"},\"deviceToken\":\"tok-trial\"}"; echo 200 ;;
    activate-ok) echo "{\"lease\":{\"kind\":\"paid\",\"expiresAt\":\"$expiry_paid\"},\"deviceToken\":\"tok-paid\"}"; echo 200 ;;
    refresh-reject) echo '{"message":"授权已过期"}'; echo 403 ;;
    deactivate-ok) echo '{"ok":true}'; echo 200 ;;
    *) echo '{"message":"unknown mode"}'; echo 500 ;;
esac
STUB
chmod +x "$CLAUDE_PHONE_CONTROL_CURL_BIN"

# 加载被测脚本的函数（source 时不执行主入口）
# shellcheck disable=SC1091
source "$REPO_ROOT/macos/phone-control.sh"

reset_state() {
    rm -rf "$CLAUDE_PHONE_CONTROL_STATE_DIR"
    : > "$STUB_CALL_LOG"
    : > "$STUB_CALL_LOG.body"
    export CLAUDE_PHONE_CONTROL_NOW_EPOCH=$NOW
}

echo "== 首次运行开始试用 =="
reset_state
STUB_MODE="trial-ok" ensure_license >/dev/null; rc=$?
assert_eq "$rc" "0" "首次运行放行"
assert_eq "$LIC_KIND" "trial" "类型为 trial"
assert_eq "$LIC_DEVICE_TOKEN" "tok-trial" "保存 deviceToken"
grep -q '"productId":"claude-phone-control"' "$STUB_CALL_LOG.body" && r=ok || r=missing
assert_eq "$r" "ok" "请求带 productId"
grep -q '/api/software-licenses/trial' "$STUB_CALL_LOG" && r=ok || r=missing
assert_eq "$r" "ok" "调用 trial 接口"
DEVICE_ID_1="$LIC_DEVICE_ID"

echo "== 有效租约不重复联网 =="
: > "$STUB_CALL_LOG"
export CLAUDE_PHONE_CONTROL_NOW_EPOCH=$((NOW + 3600))
STUB_MODE="offline" ensure_license >/dev/null; rc=$?
assert_eq "$rc" "0" "有效期内离线放行"
assert_eq "$(wc -l < "$STUB_CALL_LOG" | tr -d ' ')" "0" "近期刷新过则不调用 API"
assert_eq "$LIC_DEVICE_ID" "$DEVICE_ID_1" "deviceId 稳定不变"

echo "== 到期 + 服务器拒绝刷新 = 锁定且保留配置 =="
mkdir -p "$CLAUDE_PHONE_CONTROL_STATE_DIR"
echo "keep-me" > "$CLAUDE_PHONE_CONTROL_STATE_DIR/user-config.txt"
export CLAUDE_PHONE_CONTROL_NOW_EPOCH=$((NOW + 8 * 86400))
STUB_MODE="refresh-reject" ensure_license >/dev/null; rc=$?
assert_eq "$rc" "2" "到期后锁定（退出码 2）"
[ -f "$CLAUDE_PHONE_CONTROL_STATE_DIR/user-config.txt" ] && r=ok || r=missing
assert_eq "$r" "ok" "用户配置保留"
grep -q '"deviceToken":"tok-trial"' "$STUB_CALL_LOG.body" && r=ok || r=missing
assert_eq "$r" "ok" "refresh 请求带 deviceToken"

echo "== 离线首次运行：本地暂记试用 + 宽限 =="
reset_state
STUB_MODE="offline" ensure_license >/dev/null; rc=$?
assert_eq "$rc" "0" "离线首次运行放行（暂记试用）"
assert_eq "$LIC_PROVISIONAL" "true" "标记 provisional"
export CLAUDE_PHONE_CONTROL_NOW_EPOCH=$((NOW + 8 * 86400))
STUB_MODE="offline" ensure_license >/dev/null; rc=$?
assert_eq "$rc" "0" "到期后 3 天离线宽限内放行"
assert_eq "$DECISION_REASON" "Grace" "判定为 Grace"
export CLAUDE_PHONE_CONTROL_NOW_EPOCH=$((NOW + 11 * 86400))
STUB_MODE="offline" ensure_license >/dev/null; rc=$?
assert_eq "$rc" "2" "超过宽限期锁定"

echo "== 服务器明确拒绝试用 = 锁定，不暂记 =="
reset_state
STUB_MODE="reject" ensure_license >/dev/null; rc=$?
assert_eq "$rc" "2" "服务器拒绝时锁定"
assert_eq "$LIC_PROVISIONAL" "false" "不创建本地暂记试用"

echo "== 激活与解绑 =="
reset_state
STUB_MODE="activate-ok" cmd_activate "TEST-CODE-1234" >/dev/null; rc=$?
assert_eq "$rc" "0" "激活成功"
assert_eq "$LIC_KIND" "paid" "类型为 paid"
grep -q '"code":"TEST-CODE-1234"' "$STUB_CALL_LOG.body" && r=ok || r=missing
assert_eq "$r" "ok" "activate 请求带 code"
grep -q 'TEST-CODE-1234' "$(license_state_path)" && r=leaked || r=ok
assert_eq "$r" "ok" "激活码不落盘"
STUB_MODE="offline" cmd_deactivate "" >/dev/null; rc=$?
assert_eq "$rc" "1" "离线解绑失败并保留记录"
STUB_MODE="deactivate-ok" cmd_deactivate "" >/dev/null; rc=$?
assert_eq "$rc" "0" "解绑成功"
assert_eq "$LIC_DEVICE_TOKEN" "" "解绑清除 token"
[ -n "$LIC_DEVICE_ID" ] && r=ok || r=missing
assert_eq "$r" "ok" "解绑保留 deviceId"

echo "== license-status 输出 =="
reset_state
STUB_MODE="activate-ok" cmd_activate "TEST-CODE-1234" >/dev/null
out=$(cmd_license_status "")
case "$out" in *"已激活（付费）"*) r=ok ;; *) r=missing ;; esac
assert_eq "$r" "ok" "状态显示已激活"

echo ""
echo "共 $CHECKS 项检查，失败 $FAILURES 项"
rm -rf "$TEST_ROOT"
[ "$FAILURES" -eq 0 ]
