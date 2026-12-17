# Windows 安装脚本
# 一键安装 Phone Control Mac 到 Windows

param(
    [switch]$Uninstall
)

$INSTALL_PATH = "$env:USERPROFILE\phone-control.ps1"
$ENV_FILE = "$env:USERPROFILE\.phone-control.env"
$TASK_NAME = "PhoneControlMac"
$SCRIPT_DIR = Split-Path -Parent $MyInvocation.MyCommand.Path

# ── 安装函数 ──────────────────────────────────────────

function Install-PhoneControl {
    Write-Host "🚀 Phone Control Mac 安装程序" -ForegroundColor Cyan
    Write-Host ""

    # 步骤 1：输入密码
    Write-Host "📌 步骤 1/4: 设置连接密码" -ForegroundColor Yellow
    $passphrase = Read-Host "🔑 请输入连接密码" -AsSecureString
    $passphrasePlain = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
        [Runtime.InteropServices.Marshal]::SecureStringToBSTR($passphrase)
    )

    if ([string]::IsNullOrEmpty($passphrasePlain)) {
        Write-Host "❌ 密码不能为空" -ForegroundColor Red
        exit 1
    }

    if ($passphrasePlain.Length -lt 6) {
        Write-Host "❌ 密码长度不能少于 6 位" -ForegroundColor Red
        exit 1
    }

    Write-Host "✅ 密码设置完成" -ForegroundColor Green
    Write-Host ""

    # 步骤 2：保存密码到环境变量文件
    Write-Host "📌 步骤 2/4: 保存密码" -ForegroundColor Yellow
    "PHONE_CONTROL_PASSPHRASE=$passphrasePlain" | Out-File -FilePath $ENV_FILE -Encoding UTF8
    Write-Host "✅ 密码已保存到: $ENV_FILE" -ForegroundColor Green
    Write-Host ""

    # 步骤 3：复制脚本
    Write-Host "📌 步骤 3/4: 安装脚本" -ForegroundColor Yellow
    Copy-Item -Path "$SCRIPT_DIR\phone-control.ps1" -Destination $INSTALL_PATH -Force
    Write-Host "✅ 脚本已安装到: $INSTALL_PATH" -ForegroundColor Green
    Write-Host ""

    # 步骤 4：创建开机自启动任务
    Write-Host "📌 步骤 4/4: 设置开机自启动" -ForegroundColor Yellow
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$INSTALL_PATH`" start"
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

    try {
        Unregister-ScheduledTask -TaskName $TASK_NAME -Confirm:$false -ErrorAction SilentlyContinue
        Register-ScheduledTask -TaskName $TASK_NAME -Action $action -Trigger $trigger -Settings $settings | Out-Null
        Write-Host "✅ 开机自启动已设置" -ForegroundColor Green
    } catch {
        Write-Host "⚠️  无法设置开机自启动（需要管理员权限）" -ForegroundColor Yellow
        Write-Host "   手动设置: 任务计划程序 → 创建任务 → 使用上面的命令" -ForegroundColor Gray
    }

    Write-Host ""
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Cyan
    Write-Host "  ✅ 安装完成！" -ForegroundColor Green
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "🚀 启动服务：" -ForegroundColor Yellow
    Write-Host "   .\phone-control.ps1 start"
    Write-Host ""
    Write-Host "📊 查看状态：" -ForegroundColor Yellow
    Write-Host "   .\phone-control.ps1 status"
    Write-Host ""
    Write-Host "🛑 停止服务：" -ForegroundColor Yellow
    Write-Host "   .\phone-control.ps1 stop"
    Write-Host ""
    Write-Host "🎁 试用与激活：" -ForegroundColor Yellow
    Write-Host "   首次运行 start 自动开始 7 天免费试用；到期后 start/restart 锁定，配置保留。"
    Write-Host "   输入激活码: .\phone-control.ps1 activate <激活码>"
    Write-Host "   查看授权:   .\phone-control.ps1 license-status"
    Write-Host "   解绑本机:   .\phone-control.ps1 deactivate"
    Write-Host ""
}

# ── 卸载函数 ──────────────────────────────────────────

function Uninstall-PhoneControl {
    Write-Host "🔄 Phone Control Mac 卸载程序" -ForegroundColor Cyan
    Write-Host ""

    # 步骤 1：停止服务
    Write-Host "📌 步骤 1/3: 停止服务" -ForegroundColor Yellow
    if (Test-Path $INSTALL_PATH) {
        & $INSTALL_PATH stop 2>&1 | Out-Null
    }
    Write-Host "✅ 服务已停止" -ForegroundColor Green
    Write-Host ""

    # 步骤 2：删除计划任务
    Write-Host "📌 步骤 2/3: 删除计划任务" -ForegroundColor Yellow
    try {
        Unregister-ScheduledTask -TaskName $TASK_NAME -Confirm:$false -ErrorAction SilentlyContinue
        Write-Host "✅ 计划任务已删除" -ForegroundColor Green
    } catch {
        Write-Host "⚠️  无法删除计划任务" -ForegroundColor Yellow
    }
    Write-Host ""

    # 步骤 3：删除文件
    Write-Host "📌 步骤 3/3: 删除文件" -ForegroundColor Yellow
    Remove-Item -Path $INSTALL_PATH -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $ENV_FILE -Force -ErrorAction SilentlyContinue
    Remove-Item -Path "$env:TEMP\phone-control-refresh.ps1" -Force -ErrorAction SilentlyContinue
    Write-Host "✅ 文件已删除" -ForegroundColor Green
    Write-Host ""

    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Cyan
    Write-Host "💡 授权记录保留在 %APPDATA%\ClaudePhoneControl\license.json（试用记录不随卸载清除）；" -ForegroundColor Gray
    Write-Host "   如已激活且要释放设备名额，请在卸载前先运行 phone-control.ps1 deactivate 解绑。" -ForegroundColor Gray
    Write-Host ""
    Write-Host "  ✅ 卸载完成！" -ForegroundColor Green
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Cyan
    Write-Host ""
}

# ── 主程序 ──────────────────────────────────────────

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if ($Uninstall) {
    Uninstall-PhoneControl
} else {
    Install-PhoneControl
}
