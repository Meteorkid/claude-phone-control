# 手机远程控制 Windows - 一键启动脚本
# 用法: .\phone-control.ps1 [start|stop|status|restart]

param(
    [Parameter(Position=0)]
    [ValidateSet("start", "stop", "status", "restart")]
    [string]$Command = "start"
)

$PASSPHRASE = "000000"  # 连接密码，改成你自己的
$SCRIPT_DIR = Split-Path -Parent $MyInvocation.MyCommand.Path
$LOG_FILE = "$env:TEMP\phone-control.log"

# ── 工具函数 ──────────────────────────────────────────

# 等待 Tailscale 连接
function Ensure-Tailscale {
    # 检查 Tailscale 是否安装
    $tailscalePath = Get-Command tailscale -ErrorAction SilentlyContinue
    if (-not $tailscalePath) {
        Write-Host "❌ Tailscale 未安装" -ForegroundColor Red
        Write-Host "请先安装 Tailscale: https://tailscale.com/download" -ForegroundColor Yellow
        exit 1
    }

    # 检查 Tailscale 是否连接
    $status = tailscale status 2>&1
    if ($status -match "100\.") {
        Write-Host "✅ Tailscale 已连接" -ForegroundColor Green
        return $true
    }

    Write-Host "🔄 正在连接 Tailscale..." -ForegroundColor Yellow
    tailscale up 2>&1 | Out-Null

    # 等待连接
    $timeout = 30
    $elapsed = 0
    while ($elapsed -lt $timeout) {
        $status = tailscale status 2>&1
        if ($status -match "100\.") {
            Write-Host "✅ Tailscale 已连接" -ForegroundColor Green
            return $true
        }
        Start-Sleep -Seconds 1
        $elapsed++
    }

    Write-Host "❌ Tailscale 连接超时" -ForegroundColor Red
    return $false
}

# 等待 AoE daemon 启动
function Wait-AoEDaemon {
    param([int]$Timeout = 10)

    $elapsed = 0
    while ($elapsed -lt $Timeout) {
        $status = aoe serve --status 2>&1
        if ($status -match "running|daemon|active") {
            return $true
        }
        Start-Sleep -Seconds 1
        $elapsed++
    }
    return $false
}

# 显示连接信息（URL + 二维码 + 密码）
function Show-ConnectionInfo {
    $timeout = 15
    $elapsed = 0

    while ($elapsed -lt $timeout) {
        $aoe_status = aoe serve --status 2>&1
        $url = $aoe_status | Select-String -Pattern 'https://[^ ]+token=[a-fA-F0-9]+' | Select-Object -First 1

        if ($url) {
            $url = $url.Matches[0].Value
            Write-Host ""
            Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Cyan
            Write-Host "  ✅ 服务已启动！" -ForegroundColor Green
            Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "📱 手机扫码或点击链接：" -ForegroundColor Yellow
            Write-Host ""

            # 生成二维码（如果安装了 qrencode）
            $qrencode = Get-Command qrencode -ErrorAction SilentlyContinue
            if ($qrencode) {
                qrencode -t ANSIUTF8 $url
            } else {
                Write-Host "💡 提示: 安装 qrencode 可在终端显示二维码" -ForegroundColor Gray
            }

            Write-Host ""
            Write-Host "🔗 $url" -ForegroundColor Blue
            Write-Host ""
            Write-Host "🔑 密码: $PASSPHRASE" -ForegroundColor Magenta
            Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "💡 使用说明:" -ForegroundColor Yellow
            Write-Host "   • 手机浏览器打开链接，输入密码即可"
            Write-Host "   • 服务会在后台自动刷新 token"
            Write-Host ""
            return $true
        }

        Start-Sleep -Seconds 1
        $elapsed++
    }

    Write-Host "⚠️  无法获取连接链接，请检查 AoE 状态" -ForegroundColor Yellow
    return $false
}

# 后台 token 自动刷新（每 3.5 小时）
function Start-TokenRefresh {
    Stop-TokenRefresh  # 先停止已有的刷新进程

    $refreshScript = @"
while (`$true) {
    Start-Sleep -Seconds 12600  # 3.5 小时（token 4 小时过期，提前刷新）
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') 🔄 正在刷新 token..." | Out-File -Append -FilePath $LOG_FILE
    aoe serve --remote --passphrase "$PASSPHRASE" --daemon 2>&1 | Out-Null
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ✅ token 已刷新" | Out-File -Append -FilePath $LOG_FILE
}
"@

    $refreshScript | Out-File -FilePath "$env:TEMP\phone-control-refresh.ps1" -Encoding UTF8

    Start-Process powershell -ArgumentList "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$env:TEMP\phone-control-refresh.ps1`"" -WindowStyle Hidden
    Write-Host "✅ Token 自动刷新已启动（每 3.5 小时）" -ForegroundColor Green
}

# 停止 token 刷新进程
function Stop-TokenRefresh {
    Get-Process powershell -ErrorAction SilentlyContinue | Where-Object {
        $_.CommandLine -match "phone-control-refresh"
    } | Stop-Process -Force -ErrorAction SilentlyContinue
}

# 启动服务
function Start-Service {
    Write-Host "🚀 手机远程控制服务启动中..." -ForegroundColor Cyan
    Write-Host ""

    # 1. 检查 Tailscale
    if (-not (Ensure-Tailscale)) {
        exit 1
    }

    # 2. 启动 AoE daemon
    Write-Host "🔄 正在启动 AoE daemon..." -ForegroundColor Yellow
    Start-Process aoe -ArgumentList "serve --remote --passphrase `"$PASSPHRASE`" --daemon" -WindowStyle Hidden

    # 等待 daemon 启动
    if (Wait-AoEDaemon -Timeout 10) {
        Write-Host "✅ AoE daemon 已启动" -ForegroundColor Green
    } else {
        Write-Host "❌ AoE daemon 启动失败" -ForegroundColor Red
        Write-Host "请手动启动: aoe serve --remote --passphrase `"$PASSPHRASE`" --daemon" -ForegroundColor Yellow
        exit 1
    }

    # 3. 显示连接信息
    Show-ConnectionInfo | Out-Null

    # 4. 启动 token 自动刷新
    Start-TokenRefresh
}

# 停止服务
function Stop-Service {
    Write-Host "🔄 正在停止服务..." -ForegroundColor Yellow

    # 停止 AoE daemon
    aoe serve --stop 2>&1 | Out-Null
    Write-Host "✅ AoE daemon 已停止" -ForegroundColor Green

    # 停止 token 刷新
    Stop-TokenRefresh
    Write-Host "✅ Token 刷新已停止" -ForegroundColor Green

    Write-Host "✅ 服务已停止" -ForegroundColor Green
}

# 显示状态
function Show-Status {
    Write-Host "📊 服务状态" -ForegroundColor Cyan
    Write-Host ""

    # Tailscale 状态
    $tailscaleStatus = tailscale status 2>&1
    if ($tailscaleStatus -match "100\.") {
        Write-Host "✅ Tailscale: 已连接" -ForegroundColor Green
    } else {
        Write-Host "❌ Tailscale: 未连接" -ForegroundColor Red
    }

    # AoE 状态
    $aoeStatus = aoe serve --status 2>&1
    if ($aoeStatus -match "running|daemon|active") {
        Write-Host "✅ AoE daemon: 运行中" -ForegroundColor Green
    } else {
        Write-Host "❌ AoE daemon: 未运行" -ForegroundColor Red
    }

    # Token 刷新状态
    $refreshProcess = Get-Process powershell -ErrorAction SilentlyContinue | Where-Object {
        $_.CommandLine -match "phone-control-refresh"
    }
    if ($refreshProcess) {
        Write-Host "✅ Token 刷新: 运行中" -ForegroundColor Green
    } else {
        Write-Host "❌ Token 刷新: 未运行" -ForegroundColor Red
    }

    Write-Host ""
}

# ── 主程序 ──────────────────────────────────────────

# 设置控制台编码
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

switch ($Command) {
    "start" {
        Start-Service
    }
    "stop" {
        Stop-Service
    }
    "status" {
        Show-Status
    }
    "restart" {
        Stop-Service
        Start-Sleep -Seconds 2
        Start-Service
    }
}
