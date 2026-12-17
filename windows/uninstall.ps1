# Windows 卸载脚本
# 一键卸载 Phone Control Mac

$INSTALL_PATH = "$env:USERPROFILE\phone-control.ps1"
$ENV_FILE = "$env:USERPROFILE\.phone-control.env"
$TASK_NAME = "PhoneControlMac"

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
Write-Host "  ✅ 卸载完成！" -ForegroundColor Green
Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Cyan
Write-Host ""
Write-Host "💡 授权记录保留在 %APPDATA%\ClaudePhoneControl\license.json（试用记录不随卸载清除）；" -ForegroundColor Gray
Write-Host "   如已激活且要释放设备名额，请先运行 phone-control.ps1 deactivate 解绑再卸载。" -ForegroundColor Gray
Write-Host ""
Write-Host "💡 提示: Tailscale 和 AoE 需要手动卸载" -ForegroundColor Yellow
Write-Host "   • Tailscale: 设置 → 应用 → 卸载"
Write-Host "   • AoE: cargo uninstall aoe"
Write-Host ""
