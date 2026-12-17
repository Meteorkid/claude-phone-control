#!/bin/bash
# 手机远程控制 Mac - 一键启动脚本
# 用法: bash ~/phone-control.sh [start|stop|status|restart|activate|license-status|deactivate|help] [激活码]
#
# 子命令：
#   start           启动服务（默认）+ 后台 token 自动刷新；首次运行自动开始 7 天免费试用
#   stop            停止 AoE daemon + token 刷新进程（不受授权锁定影响）
#   status          显示服务与授权状态
#   restart         先过授权门，再 stop + start（锁定状态下不打断正在运行的服务）
#   activate <码>   输入激活码激活本机
#   license-status  查看授权状态（加 --refresh 向服务器刷新）
#   deactivate      解绑本机设备（加 --force 强制清除本机记录）
#
# 试用与激活（官方分发版）：到期后 start/restart 锁定，stop/status/activate/
# license-status/deactivate 仍可用，配置不删除。本仓库为 MIT 开源，依法自行
# 修改源码运行不受此激活机制限制（见 README）。

PASSPHRASE="${PHONE_CONTROL_PASSPHRASE:-000000}"
TOKEN_REFRESH_PID_FILE="/tmp/phone-control-refresh.pid"

PRODUCT_ID="claude-phone-control"
TRIAL_DAYS=7
OFFLINE_GRACE_DAYS=3
REFRESH_INTERVAL_SECONDS=86400

# ── 授权（试用 / 激活） ───────────────────────────────
# 状态文件与 Windows PowerShell 版共用同一 JSON 格式：
# 默认 ~/.claude-phone-control/license.json，可用环境变量覆盖目录。

license_base_url() {
    # 可用环境变量覆盖（联调/自建服务），不要把任何密钥硬编码进脚本
    local base="${CLAUDE_PHONE_CONTROL_LICENSE_BASE_URL:-https://www.imagentx.top}"
    echo "${base%/}"
}

license_state_dir() {
    echo "${CLAUDE_PHONE_CONTROL_STATE_DIR:-$HOME/.claude-phone-control}"
}

license_state_path() {
    echo "$(license_state_dir)/license.json"
}

now_epoch() {
    # CLAUDE_PHONE_CONTROL_NOW_EPOCH 仅供自动化测试注入时间
    if [ -n "${CLAUDE_PHONE_CONTROL_NOW_EPOCH:-}" ]; then
        echo "$CLAUDE_PHONE_CONTROL_NOW_EPOCH"
    else
        date +%s
    fi
}

epoch_to_iso() {
    # GNU date 与 macOS BSD date 两种写法都试
    date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ
}

iso_to_epoch() {
    [ -z "$1" ] && return 1
    # 纯数字按 Unix 秒处理
    case "$1" in
        *[!0-9]*) ;;
        *) echo "$1"; return 0 ;;
    esac
    local epoch
    epoch=$(date -u -d "$1" +%s 2>/dev/null) && { echo "$epoch"; return 0; }
    # macOS BSD date：先去掉时区后缀再按 UTC 解析
    local cleaned
    cleaned=$(echo "$1" | sed -E 's/\.[0-9]+//; s/(Z|[+-][0-9]{2}:?[0-9]{2})$//')
    epoch=$(TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%S" "$cleaned" +%s 2>/dev/null) && { echo "$epoch"; return 0; }
    return 1
}

format_local_time() {
    local epoch
    epoch=$(iso_to_epoch "$1") || { echo "未知"; return; }
    date -d "@$epoch" +"%Y-%m-%d %H:%M" 2>/dev/null || date -r "$epoch" +"%Y-%m-%d %H:%M"
}

json_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# 从 JSON 文本/文件里取字符串字段（容错解析，联调时以服务端实际字段为准）
json_get_string() {
    # $1 = JSON 文本, $2 = 字段名
    printf '%s' "$1" | grep -o "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 \
        | sed -E "s/^\"$2\"[[:space:]]*:[[:space:]]*\"//; s/\"$//"
}

json_get_bool() {
    local value
    value=$(printf '%s' "$1" | grep -o "\"$2\"[[:space:]]*:[[:space:]]*\(true\|false\)" | head -1 \
        | sed -E 's/.*:[[:space:]]*//')
    [ "$value" = "true" ] && echo "true" || echo "false"
}

new_device_id() {
    if command -v uuidgen >/dev/null 2>&1; then
        uuidgen | tr '[:upper:]' '[:lower:]'
    elif [ -r /proc/sys/kernel/random/uuid ]; then
        cat /proc/sys/kernel/random/uuid
    else
        printf '%08x-%04x-%04x-%04x-%012x' "$(date +%s)" "$RANDOM" "$RANDOM" "$RANDOM" "$(date +%s)$$"
    fi
}

device_name() {
    local name
    name=$(hostname 2>/dev/null || echo "unknown-device")
    # 去掉可能破坏 JSON 的字符
    printf '%s' "$name" | tr -d '"\\' | tr '\n' ' '
}

# 全局状态变量
LIC_DEVICE_ID=""
LIC_DEVICE_NAME=""
LIC_KIND="none"
LIC_LEASE_EXPIRES_AT=""
LIC_DEVICE_TOKEN=""
LIC_TRIAL_STARTED_AT=""
LIC_TRIAL_CONSUMED="false"
LIC_PROVISIONAL="false"
LIC_LAST_REFRESH_AT=""
LIC_LAST_SEEN_AT=""
LIC_STATE_EXISTS=0

load_license_state() {
    local path raw
    path=$(license_state_path)
    # 先重置全局状态，避免同一进程内（测试/后台刷新循环）残留上一次的值
    LIC_DEVICE_ID=""; LIC_DEVICE_NAME=""; LIC_KIND="none"
    LIC_LEASE_EXPIRES_AT=""; LIC_DEVICE_TOKEN=""; LIC_TRIAL_STARTED_AT=""
    LIC_TRIAL_CONSUMED="false"; LIC_PROVISIONAL="false"
    LIC_LAST_REFRESH_AT=""; LIC_LAST_SEEN_AT=""
    LIC_STATE_EXISTS=0
    if [ -f "$path" ]; then
        raw=$(cat "$path" 2>/dev/null)
        if [ -n "$raw" ]; then
            LIC_STATE_EXISTS=1
            LIC_DEVICE_ID=$(json_get_string "$raw" "deviceId")
            LIC_DEVICE_NAME=$(json_get_string "$raw" "deviceName")
            LIC_KIND=$(json_get_string "$raw" "kind")
            LIC_LEASE_EXPIRES_AT=$(json_get_string "$raw" "leaseExpiresAt")
            LIC_DEVICE_TOKEN=$(json_get_string "$raw" "deviceToken")
            LIC_TRIAL_STARTED_AT=$(json_get_string "$raw" "trialStartedAt")
            LIC_TRIAL_CONSUMED=$(json_get_bool "$raw" "trialConsumed")
            LIC_PROVISIONAL=$(json_get_bool "$raw" "provisional")
            LIC_LAST_REFRESH_AT=$(json_get_string "$raw" "lastRefreshAt")
            LIC_LAST_SEEN_AT=$(json_get_string "$raw" "lastSeenAt")
        fi
    fi
    [ -z "$LIC_DEVICE_ID" ] && LIC_DEVICE_ID=$(new_device_id)
    [ -z "$LIC_DEVICE_NAME" ] && LIC_DEVICE_NAME=$(device_name)
    [ -z "$LIC_KIND" ] && LIC_KIND="none"
}

save_license_state() {
    local dir path tmp
    dir=$(license_state_dir)
    path=$(license_state_path)
    mkdir -p "$dir"
    tmp="$path.tmp.$$"
    {
        printf '{\n'
        printf '  "productId": "%s",\n' "$(json_escape "$PRODUCT_ID")"
        printf '  "deviceId": "%s",\n' "$(json_escape "$LIC_DEVICE_ID")"
        printf '  "deviceName": "%s",\n' "$(json_escape "$LIC_DEVICE_NAME")"
        printf '  "kind": "%s",\n' "$(json_escape "$LIC_KIND")"
        if [ -n "$LIC_LEASE_EXPIRES_AT" ]; then
            printf '  "leaseExpiresAt": "%s",\n' "$(json_escape "$LIC_LEASE_EXPIRES_AT")"
        else
            printf '  "leaseExpiresAt": null,\n'
        fi
        if [ -n "$LIC_DEVICE_TOKEN" ]; then
            printf '  "deviceToken": "%s",\n' "$(json_escape "$LIC_DEVICE_TOKEN")"
        else
            printf '  "deviceToken": null,\n'
        fi
        if [ -n "$LIC_TRIAL_STARTED_AT" ]; then
            printf '  "trialStartedAt": "%s",\n' "$(json_escape "$LIC_TRIAL_STARTED_AT")"
        else
            printf '  "trialStartedAt": null,\n'
        fi
        printf '  "trialConsumed": %s,\n' "$LIC_TRIAL_CONSUMED"
        printf '  "provisional": %s,\n' "$LIC_PROVISIONAL"
        if [ -n "$LIC_LAST_REFRESH_AT" ]; then
            printf '  "lastRefreshAt": "%s",\n' "$(json_escape "$LIC_LAST_REFRESH_AT")"
        else
            printf '  "lastRefreshAt": null,\n'
        fi
        if [ -n "$LIC_LAST_SEEN_AT" ]; then
            printf '  "lastSeenAt": "%s"\n' "$(json_escape "$LIC_LAST_SEEN_AT")"
        else
            printf '  "lastSeenAt": null\n'
        fi
        printf '}\n'
    } > "$tmp"
    mv "$tmp" "$path"
    chmod 600 "$path" 2>/dev/null || true
}

# 调用授权 API；结果写入 API_OK/API_STATUS/API_BODY/API_TRANSIENT/API_MESSAGE
# IsTransient 语义：网络错误/5xx 可离线宽限，4xx 为服务器明确拒绝不可宽限
license_api() {
    local action="$1" body="$2"
    local base url curl_bin response curl_exit
    base=$(license_base_url)
    case "$base" in
        */api/software-licenses) url="$base/$action" ;;
        *) url="$base/api/software-licenses/$action" ;;
    esac
    curl_bin="${CLAUDE_PHONE_CONTROL_CURL_BIN:-curl}"
    response=$("$curl_bin" -sS -m 8 -w $'\n%{http_code}' \
        -H "Content-Type: application/json; charset=utf-8" \
        -H "Accept: application/json" \
        -X POST --data "$body" "$url" 2>/dev/null)
    curl_exit=$?
    API_STATUS=$(printf '%s' "$response" | tail -n 1)
    API_BODY=$(printf '%s' "$response" | sed '$d')
    case "$API_STATUS" in
        ''|*[!0-9]*) API_STATUS=0 ;;
    esac
    if [ $curl_exit -ne 0 ] || [ "$API_STATUS" -eq 0 ]; then
        API_OK=0; API_TRANSIENT=1; API_MESSAGE="网络连接失败"
        return 1
    fi
    if [ "$API_STATUS" -ge 200 ] && [ "$API_STATUS" -lt 300 ]; then
        API_OK=1; API_TRANSIENT=0; API_MESSAGE=""
        return 0
    fi
    API_OK=0
    if [ "$API_STATUS" -ge 500 ]; then API_TRANSIENT=1; else API_TRANSIENT=0; fi
    API_MESSAGE=$(json_get_string "$API_BODY" "message")
    [ -z "$API_MESSAGE" ] && API_MESSAGE=$(json_get_string "$API_BODY" "error")
    [ -z "$API_MESSAGE" ] && API_MESSAGE="服务器返回 HTTP $API_STATUS"
    return 1
}

license_request_body() {
    # $1 = 激活码（可空）, $2 = 是否带 deviceToken (1/0)
    local body
    body=$(printf '{"productId":"%s","deviceId":"%s","deviceName":"%s"' \
        "$(json_escape "$PRODUCT_ID")" "$(json_escape "$LIC_DEVICE_ID")" "$(json_escape "$LIC_DEVICE_NAME")")
    if [ -n "$1" ]; then
        body="$body,\"code\":\"$(json_escape "$1")\""
    fi
    if [ "$2" = "1" ]; then
        body="$body,\"deviceToken\":\"$(json_escape "$LIC_DEVICE_TOKEN")\""
    fi
    printf '%s}' "$body"
}

# 从 API 响应解析 lease + deviceToken 并写入状态；$1 = 默认 kind, $2 = now epoch
apply_lease_from_response() {
    local default_kind="$1" now="$2"
    local expiry token raw_kind
    expiry=""
    for field in leaseExpiresAt expiresAt expireAt validUntil trialEndsAt endsAt expiry; do
        expiry=$(json_get_string "$API_BODY" "$field")
        [ -n "$expiry" ] && break
    done
    token=$(json_get_string "$API_BODY" "deviceToken")
    [ -z "$token" ] && token=$(json_get_string "$API_BODY" "token")
    raw_kind=$(json_get_string "$API_BODY" "kind")
    [ -z "$raw_kind" ] && raw_kind=$(json_get_string "$API_BODY" "type")
    [ -z "$raw_kind" ] && raw_kind=$(json_get_string "$API_BODY" "plan")
    case "$raw_kind" in
        *trial*) LIC_KIND="trial" ;;
        *paid*|*permanent*|*lifetime*|*pro*) LIC_KIND="paid" ;;
        *) LIC_KIND="$default_kind" ;;
    esac
    if [ -n "$expiry" ]; then
        # 统一存 ISO UTC（纯数字时间戳也转换）
        local expiry_epoch
        expiry_epoch=$(iso_to_epoch "$expiry") && LIC_LEASE_EXPIRES_AT=$(epoch_to_iso "$expiry_epoch") \
            || LIC_LEASE_EXPIRES_AT="$expiry"
    elif [ "$LIC_KIND" = "trial" ]; then
        # 服务器未给到期时间时的兜底（待联调确认）
        LIC_LEASE_EXPIRES_AT=$(epoch_to_iso $((now + TRIAL_DAYS * 86400)))
    else
        LIC_LEASE_EXPIRES_AT=$(epoch_to_iso $((now + 30 * 86400)))
    fi
    [ -n "$token" ] && LIC_DEVICE_TOKEN="$token"
    LIC_PROVISIONAL="false"
    LIC_LAST_REFRESH_AT=$(epoch_to_iso "$now")
    if [ "$LIC_KIND" = "trial" ]; then
        LIC_TRIAL_CONSUMED="true"
        [ -z "$LIC_TRIAL_STARTED_AT" ] && LIC_TRIAL_STARTED_AT=$(epoch_to_iso "$now")
    fi
}

# 纯本地判定；结果写入 DECISION_REASON(Allowed|Grace|NeedTrial|Expired) / DECISION_DAYS
license_decision() {
    local now="$1" expiry_epoch grace_until
    DECISION_DAYS=0
    if [ -z "$LIC_LEASE_EXPIRES_AT" ]; then
        DECISION_REASON="NeedTrial"; return
    fi
    expiry_epoch=$(iso_to_epoch "$LIC_LEASE_EXPIRES_AT") || { DECISION_REASON="NeedTrial"; return; }
    DECISION_EXPIRY_EPOCH=$expiry_epoch
    DECISION_DAYS=$(( (expiry_epoch - now + 86399) / 86400 ))
    [ $expiry_epoch -lt $now ] && DECISION_DAYS=$(( (expiry_epoch - now) / 86400 ))
    if [ "$now" -le "$expiry_epoch" ]; then
        DECISION_REASON="Allowed"; return
    fi
    grace_until=$((expiry_epoch + OFFLINE_GRACE_DAYS * 86400))
    DECISION_GRACE_UNTIL=$grace_until
    if [ "$now" -le "$grace_until" ]; then
        DECISION_REASON="Grace"
    else
        DECISION_REASON="Expired"
    fi
}

effective_now() {
    # 系统时钟被调回时以最后见到的时间为准，避免靠改时钟延长试用
    local now last_seen_epoch
    now=$(now_epoch)
    if [ -n "$LIC_LAST_SEEN_AT" ]; then
        last_seen_epoch=$(iso_to_epoch "$LIC_LAST_SEEN_AT") || last_seen_epoch=0
        if [ "$last_seen_epoch" -gt $((now + 300)) ]; then
            echo "⚠️  检测到系统时间早于上次运行记录，授权判定按上次记录时间计算。" >&2
            echo "$last_seen_epoch"
            return
        fi
    fi
    echo "$now"
}

print_license_allowed() {
    local expiry_text
    expiry_text=$(format_local_time "$LIC_LEASE_EXPIRES_AT")
    if [ "$DECISION_REASON" = "Grace" ]; then
        echo "⚠️  授权已于 $expiry_text 到期，当前处于离线宽限期（至 $(format_local_time "$(epoch_to_iso "$DECISION_GRACE_UNTIL")")）。请联网刷新或输入激活码。"
    elif [ "$LIC_KIND" = "trial" ]; then
        if [ "$LIC_PROVISIONAL" = "true" ]; then
            echo "🎁 免费试用中：剩余约 $DECISION_DAYS 天，到期 $expiry_text（离线本地暂记，联网后以服务器判定为准）"
        else
            echo "🎁 免费试用中：剩余约 $DECISION_DAYS 天，到期 $expiry_text"
        fi
    else
        echo "✅ 已激活：授权有效至 $expiry_text（联网时自动刷新）"
    fi
}

print_locked() {
    echo ""
    echo "🔒 试用/授权已到期，手机远程控制（付费功能）已锁定。"
    if [ -n "$LIC_LEASE_EXPIRES_AT" ]; then
        echo "   到期时间：$(format_local_time "$LIC_LEASE_EXPIRES_AT")"
    fi
    if [ -n "$1" ]; then
        echo "   服务器提示：$1"
    fi
    echo "   你的配置（连接密码、授权记录）已保留，不会被删除。"
    echo ""
    echo "   输入激活码解锁："
    echo "     bash macos/phone-control.sh activate <激活码>"
    echo "   查看授权状态："
    echo "     bash macos/phone-control.sh license-status"
    echo "   停止服务 / 查看服务状态不受锁定影响：stop / status"
    echo "   激活码与价格以产品页为准：https://www.imagentx.top/zh/products/claude-phone-control"
    echo ""
}

# start/restart 前调用；返回 0 放行，2 锁定
ensure_license() {
    load_license_state
    local is_first_run=0
    [ "$LIC_STATE_EXISTS" -eq 0 ] && is_first_run=1
    local now
    now=$(effective_now)
    LIC_LAST_SEEN_AT=$(epoch_to_iso "$now")
    license_decision "$now"

    # 已有有效租约且近期刷新过：直接放行，不阻塞启动（离线可用）
    local last_refresh_epoch=0 refresh_due=1
    if [ -n "$LIC_LAST_REFRESH_AT" ]; then
        last_refresh_epoch=$(iso_to_epoch "$LIC_LAST_REFRESH_AT") || last_refresh_epoch=0
    fi
    if [ "$last_refresh_epoch" -gt 0 ] \
        && [ $((now - last_refresh_epoch)) -lt $REFRESH_INTERVAL_SECONDS ] \
        && [ -n "${DECISION_EXPIRY_EPOCH:-}" ] \
        && [ $((DECISION_EXPIRY_EPOCH - now)) -ge 172800 ]; then
        refresh_due=0
    fi
    if [ "$DECISION_REASON" = "Allowed" ] && [ "$LIC_PROVISIONAL" != "true" ] && [ $refresh_due -eq 0 ]; then
        save_license_state
        print_license_allowed
        return 0
    fi

    local use_trial=0
    if [ "$DECISION_REASON" = "NeedTrial" ] || [ "$LIC_PROVISIONAL" = "true" ] || [ -z "$LIC_DEVICE_TOKEN" ]; then
        use_trial=1
    fi
    if [ "$LIC_KIND" = "paid" ] && [ -n "$LIC_DEVICE_TOKEN" ]; then
        use_trial=0
    fi

    if [ $use_trial -eq 1 ]; then
        if [ $is_first_run -eq 1 ] || [ "$DECISION_REASON" = "NeedTrial" ]; then
            echo "🎁 首次运行，正在开始 $TRIAL_DAYS 天免费试用…"
        fi
        if license_api "trial" "$(license_request_body "" 0)"; then
            apply_lease_from_response "trial" "$now"
            save_license_state
            license_decision "$now"
            if [ "$DECISION_REASON" = "Allowed" ] || [ "$DECISION_REASON" = "Grace" ]; then
                print_license_allowed
                return 0
            fi
            print_locked ""
            return 2
        fi
        if [ "$API_TRANSIENT" -eq 0 ]; then
            save_license_state
            print_locked "$API_MESSAGE"
            return 2
        fi
        if [ "$LIC_TRIAL_CONSUMED" != "true" ] && [ "$DECISION_REASON" = "NeedTrial" ]; then
            LIC_KIND="trial"
            LIC_TRIAL_CONSUMED="true"
            LIC_PROVISIONAL="true"
            LIC_TRIAL_STARTED_AT=$(epoch_to_iso "$now")
            LIC_LEASE_EXPIRES_AT=$(epoch_to_iso $((now + TRIAL_DAYS * 86400)))
            save_license_state
            license_decision "$now"
            echo "⚠️  当前无法连接授权服务器（$API_MESSAGE），已本地暂记 $TRIAL_DAYS 天试用，联网后以服务器判定为准。"
            print_license_allowed
            return 0
        fi
        save_license_state
        if [ "$DECISION_REASON" = "Allowed" ] || [ "$DECISION_REASON" = "Grace" ]; then
            echo "⚠️  无法连接授权服务器，按本机授权记录继续（离线宽限 $OFFLINE_GRACE_DAYS 天）。"
            print_license_allowed
            return 0
        fi
        print_locked "无法连接授权服务器且本机授权已过期（含离线宽限）。"
        return 2
    fi

    # refresh 路径
    if license_api "refresh" "$(license_request_body "" 1)"; then
        local default_kind="$LIC_KIND"
        [ "$default_kind" = "none" ] && default_kind="paid"
        apply_lease_from_response "$default_kind" "$now"
        save_license_state
        license_decision "$now"
        if [ "$DECISION_REASON" = "Allowed" ] || [ "$DECISION_REASON" = "Grace" ]; then
            print_license_allowed
            return 0
        fi
        print_locked ""
        return 2
    fi
    if [ "$API_TRANSIENT" -eq 0 ]; then
        save_license_state
        print_locked "$API_MESSAGE"
        return 2
    fi
    save_license_state
    if [ "$DECISION_REASON" = "Allowed" ] || [ "$DECISION_REASON" = "Grace" ]; then
        echo "⚠️  无法连接授权服务器，按本机授权记录继续（离线宽限 $OFFLINE_GRACE_DAYS 天）。"
        print_license_allowed
        return 0
    fi
    print_locked "无法连接授权服务器且本机授权已过期（含离线宽限）。"
    return 2
}

cmd_activate() {
    local code="$1"
    if [ -z "$code" ]; then
        printf '🔑 请输入激活码: '
        read -r code
    fi
    if [ -z "$code" ]; then
        echo "❌ 激活码不能为空。"
        return 1
    fi
    load_license_state
    local now
    now=$(effective_now)
    LIC_LAST_SEEN_AT=$(epoch_to_iso "$now")
    echo "🔄 正在激活本机设备（$LIC_DEVICE_NAME）…"
    if license_api "activate" "$(license_request_body "$code" 0)"; then
        apply_lease_from_response "paid" "$now"
        save_license_state
        echo "✅ 激活成功！授权有效至 $(format_local_time "$LIC_LEASE_EXPIRES_AT")（联网时自动刷新）。"
        echo "   现在可以启动：bash macos/phone-control.sh start"
        return 0
    fi
    # 激活失败不覆盖已有授权/配置
    save_license_state
    if [ "$API_TRANSIENT" -eq 1 ]; then
        echo "❌ 激活失败：无法连接授权服务器（$API_MESSAGE）。请检查网络后重试，已有授权与配置未受影响。"
    else
        echo "❌ 激活失败：$API_MESSAGE（请核对激活码是否正确、是否已达设备上限）"
    fi
    return 1
}

cmd_deactivate() {
    local force=0
    [ "$1" = "--force" ] && force=1
    load_license_state
    if [ -z "$LIC_DEVICE_TOKEN" ]; then
        echo "ℹ️  本机没有可解绑的授权记录（尚未激活或已解绑）。配置未做任何删除。"
        return 0
    fi
    echo "🔄 正在解绑本机设备（$LIC_DEVICE_NAME）…"
    if ! license_api "deactivate" "$(license_request_body "" 1)"; then
        if [ $force -eq 0 ]; then
            echo "❌ 解绑失败：$API_MESSAGE"
            echo "   本机授权记录已保留。联网后重试，或确认要强制清除本机记录时加 --force（服务器端设备名额可能仍被占用）。"
            return 1
        fi
        echo "⚠️  服务器解绑未成功（$API_MESSAGE），按 --force 仅清除本机授权记录，服务器端设备名额可能仍被占用。"
    fi
    # 只清授权租约，保留 deviceId/试用记录与全部用户配置
    LIC_KIND="none"
    LIC_LEASE_EXPIRES_AT=""
    LIC_DEVICE_TOKEN=""
    LIC_PROVISIONAL="false"
    LIC_LAST_REFRESH_AT=""
    LIC_LAST_SEEN_AT=$(epoch_to_iso "$(now_epoch)")
    save_license_state
    echo "✅ 已解绑本机设备。连接密码等配置已保留；如需继续使用，请重新激活。"
    return 0
}

cmd_license_status() {
    local do_refresh=0
    [ "$1" = "--refresh" ] && do_refresh=1
    load_license_state
    echo "🔐 授权状态"
    if [ "$LIC_STATE_EXISTS" -eq 0 ]; then
        echo "   状态：尚未开始试用（首次运行 start 时自动开始 $TRIAL_DAYS 天免费试用）"
        echo "   激活：bash macos/phone-control.sh activate <激活码>"
        return 0
    fi
    local now
    now=$(effective_now)
    if [ $do_refresh -eq 1 ] && [ -n "$LIC_DEVICE_TOKEN" ]; then
        if license_api "refresh" "$(license_request_body "" 1)"; then
            local default_kind="$LIC_KIND"
            [ "$default_kind" = "none" ] && default_kind="paid"
            apply_lease_from_response "$default_kind" "$now"
            save_license_state
            echo "   （已向服务器刷新）"
        else
            echo "   ⚠️  服务器刷新失败（$API_MESSAGE），以下为本机记录。"
        fi
    fi
    license_decision "$now"
    case "$LIC_KIND" in
        trial) echo "   类型：免费试用" ;;
        paid) echo "   类型：已激活（付费）" ;;
        *) echo "   类型：未激活" ;;
    esac
    echo "   设备：$LIC_DEVICE_NAME（$LIC_DEVICE_ID）"
    [ -n "$LIC_LEASE_EXPIRES_AT" ] && echo "   到期：$(format_local_time "$LIC_LEASE_EXPIRES_AT")"
    case "$DECISION_REASON" in
        Allowed) echo "   状态：有效，剩余约 $DECISION_DAYS 天" ;;
        Grace) echo "   状态：已到期，离线宽限至 $(format_local_time "$(epoch_to_iso "$DECISION_GRACE_UNTIL")")，请联网刷新或激活" ;;
        NeedTrial) echo "   状态：无有效租约，首次 start 开始试用，或直接 activate 输入激活码" ;;
        *) echo "   状态：已过期，start/restart 已锁定；activate 输入激活码可解锁，配置已保留" ;;
    esac
    [ "$LIC_PROVISIONAL" = "true" ] && echo "   备注：试用为离线本地暂记，联网后以服务器判定为准"
    echo "   状态文件：$(license_state_path)"
    return 0
}

# ── 工具函数 ──────────────────────────────────────────

# 等待 Tailscale 连接
ensure_tailscale() {
    if tailscale status 2>/dev/null | grep -q "100\."; then
        echo "✅ Tailscale 已连接"
        return 0
    fi
    if ! command -v tailscale > /dev/null 2>&1 && [ ! -d "/Applications/Tailscale.app" ]; then
        echo "❌ Tailscale 未安装"
        echo "   下载地址：https://tailscale.com/download"
        return 1
    fi
    if ! pgrep -f "Tailscale" > /dev/null 2>&1; then
        echo "📡 启动 Tailscale..."
        open -a Tailscale 2>/dev/null || open -a "Tailscale.app" 2>/dev/null
        sleep 5
    fi
    echo "⏳ 等待 Tailscale 连接..."
    for i in $(seq 1 15); do
        if tailscale status 2>/dev/null | grep -q "100\."; then
            echo "✅ Tailscale 已连接"
            return 0
        fi
        sleep 2
    done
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
        echo "   aoe serve --remote --passphrase \"<你的密码>\" --daemon"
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

# 后台 token 自动刷新（每 3.5 小时）；授权到期（含宽限）后不再刷新，远程入口自然失效
start_token_refresh() {
    stop_token_refresh
    (
        while true; do
            sleep 12600
            # 授权检查：到期 + 离线宽限后停止刷新，不强制中断正在运行的会话
            load_license_state
            license_decision "$(now_epoch)"
            if [ "$DECISION_REASON" = "Expired" ] || [ "$DECISION_REASON" = "NeedTrial" ]; then
                echo "$(date '+%Y-%m-%d %H:%M:%S') 🔒 授权已到期（含离线宽限），停止 token 自动刷新" >> /tmp/phone-control.log
                break
            fi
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
    # $1 = skip-license 时跳过授权门（restart 已检查过）
    if [ "$1" != "skip-license" ]; then
        ensure_license || return $?
    fi
    if [ "$PASSPHRASE" = "000000" ]; then
        echo "⚠️  当前使用示例密码 000000，请尽快改成你自己的强密码（见 README）。"
    fi
    echo "🚀 手机远程控制服务启动中..."
    echo ""
    ensure_tailscale || return 1
    ensure_aoe_daemon || return 1
    show_connection_info
    start_token_refresh
    return 0
}

cmd_stop() {
    # 停止服务不受授权锁定影响
    echo "⏹️  正在停止服务..."
    stop_token_refresh
    aoe stop 2>/dev/null || true
    echo "✅ 服务已停止"
    return 0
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
    echo ""
    cmd_license_status
    return 0
}

cmd_restart() {
    # 先过授权门再停服务：锁定状态下不打断正在运行的会话
    ensure_license || return $?
    cmd_stop
    sleep 2
    cmd_start skip-license
}

cmd_help() {
    echo "用法: bash macos/phone-control.sh [命令] [激活码]"
    echo ""
    echo "  start           启动服务（默认；首次运行自动开始 $TRIAL_DAYS 天免费试用）"
    echo "  stop            停止服务（不受授权锁定影响）"
    echo "  status          查看服务与授权状态"
    echo "  restart         重启服务（授权到期时锁定，且不会先停掉正在运行的服务）"
    echo "  activate <码>   输入激活码激活本机（不带码则交互输入）"
    echo "  license-status  查看授权状态（加 --refresh 向服务器刷新）"
    echo "  deactivate      解绑本机设备（加 --force 强制清除本机记录）"
    echo "  help            显示本帮助"
    echo ""
    echo "环境变量:"
    echo "  CLAUDE_PHONE_CONTROL_LICENSE_BASE_URL  授权服务器地址覆盖（默认 https://www.imagentx.top）"
    echo "  CLAUDE_PHONE_CONTROL_STATE_DIR         授权状态目录覆盖（默认 ~/.claude-phone-control）"
    echo "  PHONE_CONTROL_PASSPHRASE               连接密码"
}

# ── 主入口（被 source 时只加载函数，供测试使用） ──────

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-start}" in
        start)          cmd_start ;;
        stop)           cmd_stop ;;
        status)         cmd_status ;;
        restart)        cmd_restart ;;
        activate)       cmd_activate "$2" ;;
        license-status) cmd_license_status "$2" ;;
        deactivate)     cmd_deactivate "$2" ;;
        help|--help|-h) cmd_help ;;
        *)
            echo "未知命令: $1"
            cmd_help
            exit 1
            ;;
    esac
    exit $?
fi
