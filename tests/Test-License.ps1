# 授权逻辑测试（无需 Pester，Windows PowerShell 5.1 / pwsh 7 均可运行）
# 用法: powershell -ExecutionPolicy Bypass -File tests\Test-License.ps1
#       pwsh tests/Test-License.ps1
# 全部使用 Mock API，不访问生产授权服务器。

$ErrorActionPreference = "Continue"
$script:Failures = 0
$script:Checks = 0

function Assert-True {
    param([bool]$Condition, [string]$Name)
    $script:Checks++
    if ($Condition) {
        Write-Host "  ✅ $Name"
    } else {
        $script:Failures++
        Write-Host "  ❌ $Name" -ForegroundColor Red
    }
}

# 隔离的状态目录
$script:TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("cpc-license-test-" + [guid]::NewGuid().ToString("N"))
$env:CLAUDE_PHONE_CONTROL_STATE_DIR = Join-Path $script:TestRoot "state"
Remove-Item Env:CLAUDE_PHONE_CONTROL_LICENSE_BASE_URL -ErrorAction SilentlyContinue

$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot "windows\phone-control.ps1")

Write-Host "== Invoke-LicenseApi 请求构造（stub Invoke-RestMethod） =="
$script:RestCalls = @()
function Invoke-RestMethod {
    param($Uri, $Method, $Body, $ContentType, $TimeoutSec, $Headers, [switch]$UseBasicParsing)
    $script:RestCalls += @{ Uri = $Uri; Method = $Method; Body = $Body; ContentType = $ContentType }
    return [pscustomobject]@{ lease = [pscustomobject]@{ kind = "trial"; expiresAt = "2099-01-01T00:00:00Z" }; deviceToken = "tok-http" }
}
$env:CLAUDE_PHONE_CONTROL_LICENSE_BASE_URL = "http://127.0.0.1:18765"
$apiResult = Invoke-LicenseApi -Action "activate" -Body ([ordered]@{ productId = "claude-phone-control"; deviceId = "dev-1"; deviceName = "pc"; code = "X" })
Assert-True $apiResult.Ok "API 调用成功返回"
Assert-True ($script:RestCalls[0].Uri -eq "http://127.0.0.1:18765/api/software-licenses/activate") "拼接 activate 接口 URL"
Assert-True ($script:RestCalls[0].Method -eq "Post") "使用 POST"
$sentBody = $script:RestCalls[0].Body | ConvertFrom-Json
Assert-True ($sentBody.productId -eq "claude-phone-control" -and $sentBody.code -eq "X") "JSON 请求体字段正确"
Remove-Item Function:Invoke-RestMethod
Remove-Item Env:CLAUDE_PHONE_CONTROL_LICENSE_BASE_URL

# ── Mock API ──────────────────────────────────────────
$script:ApiCalls = @()
$script:MockResponses = @{}
$script:MockNow = [datetime]::Parse("2026-12-17T00:00:00Z").ToUniversalTime()

function Invoke-LicenseApi {
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [Parameter(Mandatory = $true)]$Body
    )
    $script:ApiCalls += @{ Action = $Action; Body = $Body }
    $mock = $script:MockResponses[$Action]
    if ($null -eq $mock) {
        return @{ Ok = $false; Data = $null; StatusCode = $null; IsTransient = $true; Message = "no mock for $Action" }
    }
    return $mock
}

function New-OkResponse {
    param([string]$Kind, [datetime]$ExpiresAt, [string]$Token)
    return @{
        Ok = $true; StatusCode = 200; IsTransient = $false; Message = ""
        Data = [pscustomobject]@{
            lease = [pscustomobject]@{ kind = $Kind; expiresAt = (ConvertTo-IsoUtc $ExpiresAt) }
            deviceToken = $Token
        }
    }
}
function New-FailResponse {
    param([bool]$Transient, [string]$Message)
    $status = $null
    if (-not $Transient) { $status = 403 }
    return @{ Ok = $false; Data = $null; StatusCode = $status; IsTransient = $Transient; Message = $Message }
}

function Reset-State {
    if (Test-Path $env:CLAUDE_PHONE_CONTROL_STATE_DIR) {
        Remove-Item $env:CLAUDE_PHONE_CONTROL_STATE_DIR -Recurse -Force
    }
    $script:ApiCalls = @()
    $script:MockResponses = @{}
}

$now = $script:MockNow

Write-Host "== 基础 URL 覆盖 =="
Assert-True ((Get-LicenseBaseUrl) -eq "https://www.imagentx.top") "默认 base URL"
$env:CLAUDE_PHONE_CONTROL_LICENSE_BASE_URL = "http://127.0.0.1:9999/"
Assert-True ((Get-LicenseBaseUrl) -eq "http://127.0.0.1:9999") "环境变量覆盖 base URL 并去尾斜杠"
Remove-Item Env:CLAUDE_PHONE_CONTROL_LICENSE_BASE_URL

Write-Host "== 首次运行开始试用 =="
Reset-State
$script:MockResponses["trial"] = New-OkResponse "trial" $now.AddDays(7) "tok-trial"
$result = Ensure-License -Now $now
Assert-True $result.Allowed "首次运行放行"
Assert-True ($result.State.kind -eq "trial") "类型为 trial"
Assert-True ($result.State.deviceToken -eq "tok-trial") "保存 deviceToken"
Assert-True (Test-Path (Get-LicenseStatePath)) "状态文件已写入"
Assert-True ($script:ApiCalls.Count -eq 1 -and $script:ApiCalls[0].Action -eq "trial") "调用 trial 接口"
Assert-True ($script:ApiCalls[0].Body.productId -eq "claude-phone-control") "请求带 productId"
Assert-True (-not [string]::IsNullOrEmpty($script:ApiCalls[0].Body.deviceId)) "请求带 deviceId"
Assert-True (-not [string]::IsNullOrEmpty($script:ApiCalls[0].Body.deviceName)) "请求带 deviceName"
$deviceId1 = $result.State.deviceId

Write-Host "== 有效租约不重复联网 =="
$script:ApiCalls = @()
$result = Ensure-License -Now $now.AddHours(1)
Assert-True $result.Allowed "有效期内放行"
Assert-True ($script:ApiCalls.Count -eq 0) "近期刷新过则不调用 API"
Assert-True ($result.State.deviceId -eq $deviceId1) "deviceId 稳定不变"

Write-Host "== 到期 + 服务器拒绝刷新 = 锁定且保留配置 =="
$configFile = Join-Path $env:CLAUDE_PHONE_CONTROL_STATE_DIR "user-config.txt"
"keep-me" | Out-File $configFile -Encoding UTF8
$script:MockResponses["refresh"] = New-FailResponse $false "授权已过期"
$result = Ensure-License -Now $now.AddDays(8)
Assert-True (-not $result.Allowed) "到期后锁定"
Assert-True ($script:ApiCalls[-1].Body.deviceToken -eq "tok-trial") "refresh 请求带 deviceToken"
Assert-True (Test-Path $configFile) "用户配置保留"
Assert-True ((Read-LicenseState).deviceId -eq $deviceId1) "授权记录保留（未删除）"

Write-Host "== 离线首次运行：本地暂记试用 + 宽限 =="
Reset-State
$script:MockResponses["trial"] = New-FailResponse $true "网络连接失败"
$result = Ensure-License -Now $now
Assert-True $result.Allowed "离线首次运行放行（暂记试用）"
Assert-True ([bool]$result.State.provisional) "标记 provisional"
$result = Ensure-License -Now $now.AddDays(8)
Assert-True $result.Allowed "到期后 3 天离线宽限内放行"
Assert-True ($result.Decision.Reason -eq "Grace") "判定为 Grace"
$result = Ensure-License -Now $now.AddDays(11)
Assert-True (-not $result.Allowed) "超过宽限期锁定"

Write-Host "== 服务器明确拒绝试用 = 锁定，不暂记 =="
Reset-State
$script:MockResponses["trial"] = New-FailResponse $false "本机试用已用完"
$result = Ensure-License -Now $now
Assert-True (-not $result.Allowed) "服务器拒绝时锁定"
Assert-True (-not [bool]$result.State.provisional) "不创建本地暂记试用"

Write-Host "== 激活 =="
Reset-State
$script:MockResponses["activate"] = New-OkResponse "paid" $now.AddDays(30) "tok-paid"
$ok = Invoke-Activate -ActivationCode "TEST-CODE-1234" -Now $now
Assert-True $ok "激活成功"
Assert-True ($script:ApiCalls[-1].Body.code -eq "TEST-CODE-1234") "activate 请求带 code"
$state = Read-LicenseState
Assert-True ($state.kind -eq "paid" -and $state.deviceToken -eq "tok-paid") "保存付费租约与 token"
$rawState = Get-Content (Get-LicenseStatePath) -Raw
Assert-True ($rawState -notmatch "TEST-CODE-1234") "激活码不落盘"

Write-Host "== 激活失败保留已有授权 =="
$script:MockResponses["activate"] = New-FailResponse $false "激活码无效"
$ok = Invoke-Activate -ActivationCode "WRONG" -Now $now.AddDays(1)
Assert-True (-not $ok) "错误激活码返回失败"
$state = Read-LicenseState
Assert-True ($state.kind -eq "paid" -and $state.deviceToken -eq "tok-paid") "已有授权未被覆盖"

Write-Host "== 解绑 =="
$script:MockResponses["deactivate"] = New-FailResponse $true "网络连接失败"
$ok = Invoke-Deactivate -Now $now.AddDays(2)
Assert-True (-not $ok) "离线解绑失败并保留记录"
Assert-True ((Read-LicenseState).deviceToken -eq "tok-paid") "失败时 token 保留"
$script:MockResponses["deactivate"] = @{ Ok = $true; Data = [pscustomobject]@{}; StatusCode = 200; IsTransient = $false; Message = "" }
$ok = Invoke-Deactivate -Now $now.AddDays(2)
Assert-True $ok "解绑成功"
$state = Read-LicenseState
Assert-True ([string]::IsNullOrEmpty("$($state.deviceToken)") -and $state.kind -eq "none") "解绑清除租约"
Assert-True (-not [string]::IsNullOrEmpty("$($state.deviceId)")) "解绑保留 deviceId"
Assert-True ($script:ApiCalls[-1].Body.deviceToken -eq "tok-paid") "deactivate 请求带 deviceToken"

Write-Host "== 租约字段容错解析 =="
$flat = [pscustomobject]@{ expiresAt = 1798761600; deviceToken = "tok-flat" }
$fields = Resolve-LeaseFields $flat "paid" $now
Assert-True ($fields.DeviceToken -eq "tok-flat") "扁平字段 deviceToken"
Assert-True ($null -ne $fields.ExpiresAt) "Unix 时间戳到期时间"
$nested = [pscustomobject]@{ data = [pscustomobject]@{ lease = [pscustomobject]@{ trialEndsAt = (ConvertTo-IsoUtc $now.AddDays(7)) }; deviceToken = "tok-nested" } }
$fields = Resolve-LeaseFields $nested "trial" $now
Assert-True ($fields.DeviceToken -eq "tok-nested") "data.lease 嵌套字段"

Write-Host "== 时钟回拨 =="
$state = New-LicenseState
$state.lastSeenAt = ConvertTo-IsoUtc $now.AddDays(20)
$effective = Get-EffectiveNow $state $now
Assert-True ($effective -eq $now.AddDays(20)) "时钟回拨时按 lastSeenAt 判定"

Write-Host ""
Write-Host "共 $script:Checks 项检查，失败 $script:Failures 项"
Remove-Item $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue
if ($script:Failures -gt 0) { exit 1 }
exit 0
