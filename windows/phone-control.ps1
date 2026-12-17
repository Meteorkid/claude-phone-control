# 手机远程控制 Windows - 一键启动脚本
# 用法: .\phone-control.ps1 [start|stop|status|restart|activate|license-status|deactivate|help] [激活码]
#
# 试用与激活（官方分发版）：
#   首次运行 start 自动开始 7 天试用；到期后 start/restart 锁定，
#   stop/status/activate/license-status/deactivate 仍可用，配置不删除。
#   本仓库为 MIT 开源，依法自行修改源码运行不受此激活机制限制（见 README）。

param(
    [Parameter(Position = 0)]
    [ValidateSet("start", "stop", "status", "restart", "activate", "license-status", "deactivate", "help")]
    [string]$Command = "start",

    [Parameter(Position = 1)]
    [string]$Code,

    # deactivate 时：服务器解绑失败也强制清除本机授权记录（服务器端设备名额可能仍被占用）
    [switch]$Force,

    # license-status 时：先向服务器刷新授权再显示
    [switch]$Refresh
)

$SCRIPT_DIR = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:ProductId = "claude-phone-control"
$script:TrialDays = 7
$script:OfflineGraceDays = 3
$script:RefreshIntervalHours = 24

# ── 路径与配置 ────────────────────────────────────────

function Test-IsWindowsPlatform {
    # Windows PowerShell 5.1 没有 $IsWindows；用 OSVersion 判断，兼容 pwsh 跨平台
    return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

function Get-TempDirectory {
    $temp = [System.IO.Path]::GetTempPath()
    if ([string]::IsNullOrEmpty($temp)) { $temp = $HOME }
    return $temp
}

$LOG_FILE = Join-Path (Get-TempDirectory) "phone-control.log"
$REFRESH_PID_FILE = Join-Path (Get-TempDirectory) "phone-control-refresh.pid"
$REFRESH_SCRIPT_FILE = Join-Path (Get-TempDirectory) "phone-control-refresh.ps1"

function Get-Passphrase {
    # 优先环境变量，其次 install.ps1 保存的 ~/.phone-control.env，最后示例密码
    if (-not [string]::IsNullOrEmpty($env:PHONE_CONTROL_PASSPHRASE)) {
        return $env:PHONE_CONTROL_PASSPHRASE
    }
    $homeDir = $HOME
    if ([string]::IsNullOrEmpty($homeDir)) { $homeDir = $env:USERPROFILE }
    if (-not [string]::IsNullOrEmpty($homeDir)) {
        $envFile = Join-Path $homeDir ".phone-control.env"
        if (Test-Path $envFile) {
            foreach ($line in (Get-Content $envFile -ErrorAction SilentlyContinue)) {
                if ($line -match '^\s*PHONE_CONTROL_PASSPHRASE\s*=\s*(.+?)\s*$') {
                    return $Matches[1].Trim('"').Trim("'")
                }
            }
        }
    }
    return "000000"
}

$PASSPHRASE = Get-Passphrase

# ── 授权（试用 / 激活） ───────────────────────────────

function Get-LicenseBaseUrl {
    # 可用环境变量覆盖（联调/自建服务），不要把任何密钥硬编码进脚本
    $base = $env:CLAUDE_PHONE_CONTROL_LICENSE_BASE_URL
    if ([string]::IsNullOrEmpty($base)) { $base = "https://www.imagentx.top" }
    return $base.TrimEnd('/')
}

function Get-LicenseStateDirectory {
    if (-not [string]::IsNullOrEmpty($env:CLAUDE_PHONE_CONTROL_STATE_DIR)) {
        return $env:CLAUDE_PHONE_CONTROL_STATE_DIR
    }
    if (Test-IsWindowsPlatform) {
        $appdata = $env:APPDATA
        if ([string]::IsNullOrEmpty($appdata)) { $appdata = Join-Path $env:USERPROFILE "AppData\Roaming" }
        return (Join-Path $appdata "ClaudePhoneControl")
    }
    # pwsh on macOS/Linux：与 macos/phone-control.sh 共用同一目录
    return (Join-Path $HOME ".claude-phone-control")
}

function Get-LicenseStatePath {
    return (Join-Path (Get-LicenseStateDirectory) "license.json")
}

function Get-DeviceName {
    $name = $env:COMPUTERNAME
    if ([string]::IsNullOrEmpty($name)) {
        try { $name = [System.Net.Dns]::GetHostName() } catch { $name = "" }
    }
    if ([string]::IsNullOrEmpty($name)) { $name = "unknown-device" }
    return $name
}

function ConvertTo-IsoUtc {
    param([datetime]$Value)
    return $Value.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ", [System.Globalization.CultureInfo]::InvariantCulture)
}

function ConvertFrom-IsoUtc {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq "") { return $null }
    # 兼容服务器返回 Unix 秒/毫秒时间戳
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or "$Value" -match '^\d{10,13}$') {
        $num = [double]$Value
        if ($num -gt 9999999999) { $num = $num / 1000 }
        return ([datetime]"1970-01-01T00:00:00Z").AddSeconds($num).ToUniversalTime()
    }
    $parsed = [datetime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    if ([datetime]::TryParse("$Value", [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
        return $parsed.ToUniversalTime()
    }
    return $null
}

function Format-LocalTime {
    param($Value)
    $dt = ConvertFrom-IsoUtc $Value
    if ($null -eq $dt) { return "未知" }
    return $dt.ToLocalTime().ToString("yyyy-MM-dd HH:mm", [System.Globalization.CultureInfo]::InvariantCulture)
}

function New-LicenseState {
    return [pscustomobject][ordered]@{
        productId      = $script:ProductId
        deviceId       = [guid]::NewGuid().ToString()
        deviceName     = Get-DeviceName
        kind           = "none"          # none | trial | paid
        leaseExpiresAt = $null
        deviceToken    = $null
        trialStartedAt = $null
        trialConsumed  = $false
        provisional    = $false          # 离线本地暂记试用，未经服务器确认
        lastRefreshAt  = $null
        lastSeenAt     = $null
    }
}

function Read-LicenseState {
    $path = Get-LicenseStatePath
    if (-not (Test-Path $path)) { return $null }
    try {
        $raw = Get-Content $path -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        $state = $raw | ConvertFrom-Json -ErrorAction Stop
        # 补齐旧版本/手工编辑缺失的字段，不丢弃已有配置
        $defaults = New-LicenseState
        foreach ($prop in $defaults.PSObject.Properties) {
            if ($null -eq $state.PSObject.Properties[$prop.Name]) {
                $state | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value
            }
        }
        if ([string]::IsNullOrEmpty("$($state.deviceId)")) { $state.deviceId = [guid]::NewGuid().ToString() }
        if ([string]::IsNullOrEmpty("$($state.deviceName)")) { $state.deviceName = Get-DeviceName }
        return $state
    } catch {
        $backup = "$path.corrupt-" + (Get-Date -Format "yyyyMMddHHmmss")
        try { Move-Item $path $backup -Force } catch { }
        Write-Host "⚠️  授权状态文件损坏，已备份为 $backup，将重新登记本机设备。" -ForegroundColor Yellow
        return $null
    }
}

function Save-LicenseState {
    param($State)
    $dir = Get-LicenseStateDirectory
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $path = Get-LicenseStatePath
    $tmp = "$path.tmp"
    ($State | ConvertTo-Json -Depth 5) | Out-File -FilePath $tmp -Encoding UTF8
    Move-Item $tmp $path -Force
    if (-not (Test-IsWindowsPlatform)) {
        $chmod = Get-Command chmod -ErrorAction SilentlyContinue
        if ($chmod) { & chmod 600 $path 2>$null }
    }
    return $path
}

function Get-PropValue {
    param($Object, [string[]]$Names)
    if ($null -eq $Object) { return $null }
    foreach ($name in $Names) {
        if ($Object -is [System.Collections.IDictionary]) {
            if ($Object.Contains($name) -and $null -ne $Object[$name] -and "$($Object[$name])" -ne "") {
                return $Object[$name]
            }
        } else {
            $prop = $Object.PSObject.Properties[$name]
            if ($null -ne $prop -and $null -ne $prop.Value -and "$($prop.Value)" -ne "") {
                return $prop.Value
            }
        }
    }
    return $null
}

function Resolve-LeaseFields {
    # 服务器约定返回 lease + deviceToken；字段位置做容错解析，联调时以服务端实际字段为准
    param($Data, [string]$DefaultKind, [datetime]$Now)
    $containers = @($Data)
    foreach ($key in @("lease", "data", "license")) {
        $nested = Get-PropValue $Data @($key)
        if ($null -ne $nested -and $nested -isnot [string]) { $containers += $nested }
    }
    $dataNested = Get-PropValue $Data @("data")
    if ($null -ne $dataNested -and $dataNested -isnot [string]) {
        $leaseNested = Get-PropValue $dataNested @("lease", "license")
        if ($null -ne $leaseNested -and $leaseNested -isnot [string]) { $containers += $leaseNested }
    }

    $expiry = $null; $token = $null; $kind = $null
    foreach ($c in $containers) {
        if ($null -eq $expiry) {
            $expiry = ConvertFrom-IsoUtc (Get-PropValue $c @("leaseExpiresAt", "expiresAt", "expireAt", "validUntil", "trialEndsAt", "endsAt", "expiry"))
        }
        if ($null -eq $token) { $token = Get-PropValue $c @("deviceToken", "token") }
        if ($null -eq $kind) {
            $rawKind = Get-PropValue $c @("kind", "type", "plan")
            if ("$rawKind" -match "trial") { $kind = "trial" }
            elseif ("$rawKind" -match "paid|permanent|lifetime|pro") { $kind = "paid" }
        }
    }
    if ($null -eq $kind) { $kind = $DefaultKind }
    if ($null -eq $expiry) {
        # 服务器未给到期时间时的兜底（待联调确认）：试用 7 天，付费先按 30 天租约刷新
        if ($kind -eq "trial") { $expiry = $Now.AddDays($script:TrialDays) }
        else { $expiry = $Now.AddDays(30) }
    }
    return @{ Kind = $kind; ExpiresAt = $expiry; DeviceToken = $token }
}

function Invoke-LicenseApi {
    # 返回 @{ Ok; Data; StatusCode; IsTransient; Message }
    # IsTransient = 网络错误/5xx（可离线宽限）；4xx = 服务器明确拒绝（不可宽限）
    param(
        [Parameter(Mandatory = $true)][ValidateSet("trial", "activate", "refresh", "deactivate")][string]$Action,
        [Parameter(Mandatory = $true)]$Body
    )
    $base = Get-LicenseBaseUrl
    if ($base -match '/api/software-licenses$') { $url = "$base/$Action" }
    else { $url = "$base/api/software-licenses/$Action" }

    try {
        # Windows PowerShell 5.1 默认 TLS 可能过旧
        try {
            [System.Net.ServicePointManager]::SecurityProtocol =
                [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        } catch { }
        $json = $Body | ConvertTo-Json -Depth 5 -Compress
        $params = @{
            Uri         = $url
            Method      = "Post"
            Body        = $json
            ContentType = "application/json; charset=utf-8"
            TimeoutSec  = 8
            Headers     = @{ Accept = "application/json" }
        }
        # UseBasicParsing 仅 Windows PowerShell 5.1 需要，pwsh 7 已移除该参数的必要性但仍兼容
        if ($PSVersionTable.PSVersion.Major -lt 6) { $params["UseBasicParsing"] = $true }
        $data = Invoke-RestMethod @params
        return @{ Ok = $true; Data = $data; StatusCode = 200; IsTransient = $false; Message = "" }
    } catch {
        $status = $null
        $message = $_.Exception.Message
        try {
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
                $status = [int]$_.Exception.Response.StatusCode
            }
        } catch { }
        # 尽量解析服务器返回的中文/英文错误信息
        try {
            $detail = $_.ErrorDetails.Message
            if (-not [string]::IsNullOrEmpty($detail)) {
                $parsed = $detail | ConvertFrom-Json -ErrorAction Stop
                $serverMsg = Get-PropValue $parsed @("message", "error", "detail")
                if (-not [string]::IsNullOrEmpty("$serverMsg")) { $message = "$serverMsg" }
            }
        } catch { }
        $isTransient = ($null -eq $status) -or ($status -ge 500)
        return @{ Ok = $false; Data = $null; StatusCode = $status; IsTransient = $isTransient; Message = $message }
    }
}

function New-LicenseRequestBody {
    param($State, [string]$ActivationCode, [switch]$IncludeToken)
    $body = [ordered]@{
        productId  = $script:ProductId
        deviceId   = "$($State.deviceId)"
        deviceName = "$($State.deviceName)"
    }
    if (-not [string]::IsNullOrEmpty($ActivationCode)) { $body["code"] = $ActivationCode }
    if ($IncludeToken) { $body["deviceToken"] = "$($State.deviceToken)" }
    return $body
}

function Apply-LeaseToState {
    param($State, $Fields, [datetime]$Now)
    $State.kind = $Fields.Kind
    $State.leaseExpiresAt = ConvertTo-IsoUtc $Fields.ExpiresAt
    if (-not [string]::IsNullOrEmpty("$($Fields.DeviceToken)")) {
        $State.deviceToken = "$($Fields.DeviceToken)"
    }
    $State.provisional = $false
    $State.lastRefreshAt = ConvertTo-IsoUtc $Now
    if ($Fields.Kind -eq "trial") {
        $State.trialConsumed = $true
        if ([string]::IsNullOrEmpty("$($State.trialStartedAt)")) {
            $State.trialStartedAt = ConvertTo-IsoUtc $Now
        }
    }
}

function Get-LicenseDecision {
    # 纯本地判定，不联网。Reason: Allowed | Grace | NeedTrial | Expired
    param($State, [datetime]$Now)
    if ($null -eq $State -or [string]::IsNullOrEmpty("$($State.leaseExpiresAt)")) {
        return @{ Allowed = $false; Reason = "NeedTrial"; DaysRemaining = 0; ExpiresAt = $null }
    }
    $expiry = ConvertFrom-IsoUtc $State.leaseExpiresAt
    if ($null -eq $expiry) {
        return @{ Allowed = $false; Reason = "NeedTrial"; DaysRemaining = 0; ExpiresAt = $null }
    }
    $days = [math]::Ceiling(($expiry - $Now).TotalDays)
    if ($Now -le $expiry) {
        return @{ Allowed = $true; Reason = "Allowed"; DaysRemaining = $days; ExpiresAt = $expiry }
    }
    $graceUntil = $expiry.AddDays($script:OfflineGraceDays)
    if ($Now -le $graceUntil) {
        return @{ Allowed = $true; Reason = "Grace"; DaysRemaining = $days; ExpiresAt = $expiry; GraceUntil = $graceUntil }
    }
    return @{ Allowed = $false; Reason = "Expired"; DaysRemaining = $days; ExpiresAt = $expiry; GraceUntil = $graceUntil }
}

function Get-EffectiveNow {
    param($State, [datetime]$Now)
    # 系统时钟被调回时以最后见到的时间为准，避免靠改时钟延长试用
    $lastSeen = ConvertFrom-IsoUtc $State.lastSeenAt
    if ($null -ne $lastSeen -and $lastSeen -gt $Now.AddMinutes(5)) {
        Write-Host "⚠️  检测到系统时间早于上次运行记录，授权判定按上次记录时间计算。" -ForegroundColor Yellow
        return $lastSeen
    }
    return $Now
}

function Write-LicenseAllowedMessage {
    param($State, $Decision)
    $expiryText = Format-LocalTime $State.leaseExpiresAt
    if ($Decision.Reason -eq "Grace") {
        Write-Host "⚠️  授权已于 $expiryText 到期，当前处于离线宽限期（至 $(Format-LocalTime (ConvertTo-IsoUtc $Decision.GraceUntil))）。请联网刷新或输入激活码。" -ForegroundColor Yellow
    } elseif ($State.kind -eq "trial") {
        $extra = ""
        if ($State.provisional) { $extra = "（离线本地暂记，联网后以服务器判定为准）" }
        Write-Host "🎁 免费试用中：剩余约 $($Decision.DaysRemaining) 天，到期 $expiryText$extra" -ForegroundColor Cyan
    } else {
        Write-Host "✅ 已激活：授权有效至 $expiryText（联网时自动刷新）" -ForegroundColor Green
    }
}

function Write-LockedMessage {
    param($State, [string]$ServerMessage)
    Write-Host ""
    Write-Host "🔒 试用/授权已到期，手机远程控制（付费功能）已锁定。" -ForegroundColor Red
    if ($State -and -not [string]::IsNullOrEmpty("$($State.leaseExpiresAt)")) {
        Write-Host "   到期时间：$(Format-LocalTime $State.leaseExpiresAt)" -ForegroundColor Yellow
    }
    if (-not [string]::IsNullOrEmpty($ServerMessage)) {
        Write-Host "   服务器提示：$ServerMessage" -ForegroundColor Yellow
    }
    Write-Host "   你的配置（连接密码、授权记录）已保留，不会被删除。" -ForegroundColor Gray
    Write-Host ""
    Write-Host "   输入激活码解锁：" -ForegroundColor Cyan
    Write-Host "     .\windows\phone-control.ps1 activate <激活码>"
    Write-Host "   查看授权状态："
    Write-Host "     .\windows\phone-control.ps1 license-status"
    Write-Host "   停止服务 / 查看服务状态不受锁定影响：stop / status"
    Write-Host "   激活码与价格以产品页为准：https://www.imagentx.top/zh/products/claude-phone-control"
    Write-Host ""
}

function Ensure-License {
    # start/restart 前调用。返回 @{ Allowed; State; Decision }
    param([datetime]$Now = [datetime]::UtcNow)
    $state = Read-LicenseState
    $isFirstRun = ($null -eq $state)
    if ($isFirstRun) { $state = New-LicenseState }
    $effectiveNow = Get-EffectiveNow $state $Now
    $state.lastSeenAt = ConvertTo-IsoUtc $effectiveNow
    $decision = Get-LicenseDecision $state $effectiveNow

    # 已有有效租约且近期刷新过：直接放行，不阻塞启动（离线可用）
    $lastRefresh = ConvertFrom-IsoUtc $state.lastRefreshAt
    $refreshDue = ($null -eq $lastRefresh) -or
        (($effectiveNow - $lastRefresh).TotalHours -ge $script:RefreshIntervalHours) -or
        ($decision.ExpiresAt -and ($decision.ExpiresAt - $effectiveNow).TotalHours -lt 48)
    if ($decision.Reason -eq "Allowed" -and -not $state.provisional -and -not $refreshDue) {
        Save-LicenseState $state | Out-Null
        Write-LicenseAllowedMessage $state $decision
        return @{ Allowed = $true; State = $state; Decision = $decision }
    }

    # 需要联网：无租约/暂记试用走 trial，已有 deviceToken 走 refresh
    $useTrial = ($decision.Reason -eq "NeedTrial") -or $state.provisional -or
        [string]::IsNullOrEmpty("$($state.deviceToken)")
    if ($useTrial -and $state.kind -eq "paid" -and -not [string]::IsNullOrEmpty("$($state.deviceToken)")) {
        $useTrial = $false
    }

    if ($useTrial) {
        if ($isFirstRun -or $decision.Reason -eq "NeedTrial") {
            Write-Host "🎁 首次运行，正在开始 $($script:TrialDays) 天免费试用…" -ForegroundColor Cyan
        }
        $result = Invoke-LicenseApi -Action "trial" -Body (New-LicenseRequestBody $state)
        if ($result.Ok) {
            $fields = Resolve-LeaseFields $result.Data "trial" $effectiveNow
            Apply-LeaseToState $state $fields $effectiveNow
            Save-LicenseState $state | Out-Null
            $decision = Get-LicenseDecision $state $effectiveNow
            if ($decision.Allowed) {
                Write-LicenseAllowedMessage $state $decision
                return @{ Allowed = $true; State = $state; Decision = $decision }
            }
            Write-LockedMessage $state ""
            return @{ Allowed = $false; State = $state; Decision = $decision }
        }
        if (-not $result.IsTransient) {
            # 服务器明确拒绝（如本机试用已用完）：锁定，保留配置与激活入口
            Save-LicenseState $state | Out-Null
            Write-LockedMessage $state $result.Message
            return @{ Allowed = $false; State = $state; Decision = $decision }
        }
        # 网络/服务器暂时不可用
        if (-not $state.trialConsumed -and $decision.Reason -eq "NeedTrial") {
            $state.kind = "trial"
            $state.trialConsumed = $true
            $state.provisional = $true
            $state.trialStartedAt = ConvertTo-IsoUtc $effectiveNow
            $state.leaseExpiresAt = ConvertTo-IsoUtc $effectiveNow.AddDays($script:TrialDays)
            Save-LicenseState $state | Out-Null
            $decision = Get-LicenseDecision $state $effectiveNow
            Write-Host "⚠️  当前无法连接授权服务器（$($result.Message)），已本地暂记 $($script:TrialDays) 天试用，联网后以服务器判定为准。" -ForegroundColor Yellow
            Write-LicenseAllowedMessage $state $decision
            return @{ Allowed = $true; State = $state; Decision = $decision }
        }
        # 已有暂记/本地租约：按本地判定（含离线宽限）
        Save-LicenseState $state | Out-Null
        if ($decision.Allowed) {
            Write-Host "⚠️  无法连接授权服务器，按本机授权记录继续（离线宽限 $($script:OfflineGraceDays) 天）。" -ForegroundColor Yellow
            Write-LicenseAllowedMessage $state $decision
            return @{ Allowed = $true; State = $state; Decision = $decision }
        }
        Write-LockedMessage $state "无法连接授权服务器且本机授权已过期（含离线宽限）。"
        return @{ Allowed = $false; State = $state; Decision = $decision }
    }

    # refresh 路径
    $result = Invoke-LicenseApi -Action "refresh" -Body (New-LicenseRequestBody $state -IncludeToken)
    if ($result.Ok) {
        $defaultKind = $state.kind
        if ($defaultKind -eq "none") { $defaultKind = "paid" }
        $fields = Resolve-LeaseFields $result.Data $defaultKind $effectiveNow
        Apply-LeaseToState $state $fields $effectiveNow
        Save-LicenseState $state | Out-Null
        $decision = Get-LicenseDecision $state $effectiveNow
        if ($decision.Allowed) {
            Write-LicenseAllowedMessage $state $decision
            return @{ Allowed = $true; State = $state; Decision = $decision }
        }
        Write-LockedMessage $state ""
        return @{ Allowed = $false; State = $state; Decision = $decision }
    }
    if (-not $result.IsTransient) {
        # 服务器明确拒绝刷新（撤销/过期/设备已解绑）：锁定，不删配置
        Save-LicenseState $state | Out-Null
        Write-LockedMessage $state $result.Message
        return @{ Allowed = $false; State = $state; Decision = $decision }
    }
    Save-LicenseState $state | Out-Null
    if ($decision.Allowed) {
        Write-Host "⚠️  无法连接授权服务器，按本机授权记录继续（离线宽限 $($script:OfflineGraceDays) 天）。" -ForegroundColor Yellow
        Write-LicenseAllowedMessage $state $decision
        return @{ Allowed = $true; State = $state; Decision = $decision }
    }
    Write-LockedMessage $state "无法连接授权服务器且本机授权已过期（含离线宽限）。"
    return @{ Allowed = $false; State = $state; Decision = $decision }
}

function Invoke-Activate {
    param([string]$ActivationCode, [datetime]$Now = [datetime]::UtcNow)
    if ([string]::IsNullOrWhiteSpace($ActivationCode)) {
        $ActivationCode = Read-Host "🔑 请输入激活码"
    }
    if ([string]::IsNullOrWhiteSpace($ActivationCode)) {
        Write-Host "❌ 激活码不能为空。" -ForegroundColor Red
        return $false
    }
    $state = Read-LicenseState
    if ($null -eq $state) { $state = New-LicenseState }
    $effectiveNow = Get-EffectiveNow $state $Now
    $state.lastSeenAt = ConvertTo-IsoUtc $effectiveNow

    Write-Host "🔄 正在激活本机设备（$($state.deviceName)）…" -ForegroundColor Cyan
    $result = Invoke-LicenseApi -Action "activate" -Body (New-LicenseRequestBody $state -ActivationCode $ActivationCode.Trim())
    if (-not $result.Ok) {
        # 激活失败不覆盖已有授权/配置
        Save-LicenseState $state | Out-Null
        if ($result.IsTransient) {
            Write-Host "❌ 激活失败：无法连接授权服务器（$($result.Message)）。请检查网络后重试，已有授权与配置未受影响。" -ForegroundColor Red
        } else {
            Write-Host "❌ 激活失败：$($result.Message)（请核对激活码是否正确、是否已达设备上限）" -ForegroundColor Red
        }
        return $false
    }
    $fields = Resolve-LeaseFields $result.Data "paid" $effectiveNow
    Apply-LeaseToState $state $fields $effectiveNow
    Save-LicenseState $state | Out-Null
    Write-Host "✅ 激活成功！授权有效至 $(Format-LocalTime $state.leaseExpiresAt)（联网时自动刷新）。" -ForegroundColor Green
    Write-Host "   现在可以启动：.\windows\phone-control.ps1 start" -ForegroundColor Cyan
    return $true
}

function Invoke-Deactivate {
    param([switch]$ForceLocal, [datetime]$Now = [datetime]::UtcNow)
    $state = Read-LicenseState
    if ($null -eq $state -or [string]::IsNullOrEmpty("$($state.deviceToken)")) {
        Write-Host "ℹ️  本机没有可解绑的授权记录（尚未激活或已解绑）。配置未做任何删除。" -ForegroundColor Yellow
        return $true
    }
    Write-Host "🔄 正在解绑本机设备（$($state.deviceName)）…" -ForegroundColor Cyan
    $result = Invoke-LicenseApi -Action "deactivate" -Body (New-LicenseRequestBody $state -IncludeToken)
    if (-not $result.Ok -and -not $ForceLocal) {
        Write-Host "❌ 解绑失败：$($result.Message)" -ForegroundColor Red
        Write-Host "   本机授权记录已保留。联网后重试，或确认要强制清除本机记录时加 -Force（服务器端设备名额可能仍被占用）。" -ForegroundColor Yellow
        return $false
    }
    if (-not $result.Ok -and $ForceLocal) {
        Write-Host "⚠️  服务器解绑未成功（$($result.Message)），按 -Force 仅清除本机授权记录，服务器端设备名额可能仍被占用。" -ForegroundColor Yellow
    }
    # 只清授权租约，保留 deviceId/试用记录与全部用户配置
    $state.kind = "none"
    $state.leaseExpiresAt = $null
    $state.deviceToken = $null
    $state.provisional = $false
    $state.lastRefreshAt = $null
    $state.lastSeenAt = ConvertTo-IsoUtc $Now
    Save-LicenseState $state | Out-Null
    Write-Host "✅ 已解绑本机设备。连接密码等配置已保留；如需继续使用，请重新激活。" -ForegroundColor Green
    return $true
}

function Show-LicenseStatus {
    param([switch]$DoRefresh, [datetime]$Now = [datetime]::UtcNow)
    $state = Read-LicenseState
    Write-Host "🔐 授权状态" -ForegroundColor Cyan
    if ($null -eq $state) {
        Write-Host "   状态：尚未开始试用（首次运行 start 时自动开始 $($script:TrialDays) 天免费试用）"
        Write-Host "   激活：.\windows\phone-control.ps1 activate <激活码>"
        return $true
    }
    if ($DoRefresh -and -not [string]::IsNullOrEmpty("$($state.deviceToken)")) {
        $result = Invoke-LicenseApi -Action "refresh" -Body (New-LicenseRequestBody $state -IncludeToken)
        if ($result.Ok) {
            $defaultKind = $state.kind
            if ($defaultKind -eq "none") { $defaultKind = "paid" }
            Apply-LeaseToState $state (Resolve-LeaseFields $result.Data $defaultKind $Now) $Now
            Save-LicenseState $state | Out-Null
            Write-Host "   （已向服务器刷新）" -ForegroundColor Gray
        } else {
            Write-Host "   ⚠️  服务器刷新失败（$($result.Message)），以下为本机记录。" -ForegroundColor Yellow
        }
    }
    $effectiveNow = Get-EffectiveNow $state $Now
    $decision = Get-LicenseDecision $state $effectiveNow
    $kindText = switch ($state.kind) {
        "trial" { "免费试用" }
        "paid" { "已激活（付费）" }
        default { "未激活" }
    }
    Write-Host "   类型：$kindText"
    Write-Host "   设备：$($state.deviceName)（$($state.deviceId)）"
    if (-not [string]::IsNullOrEmpty("$($state.leaseExpiresAt)")) {
        Write-Host "   到期：$(Format-LocalTime $state.leaseExpiresAt)"
    }
    if ($decision.Reason -eq "Allowed") {
        Write-Host "   状态：有效，剩余约 $($decision.DaysRemaining) 天" -ForegroundColor Green
    } elseif ($decision.Reason -eq "Grace") {
        Write-Host "   状态：已到期，离线宽限至 $(Format-LocalTime (ConvertTo-IsoUtc $decision.GraceUntil))，请联网刷新或激活" -ForegroundColor Yellow
    } elseif ($decision.Reason -eq "NeedTrial") {
        Write-Host "   状态：无有效租约，首次 start 开始试用，或直接 activate 输入激活码" -ForegroundColor Yellow
    } else {
        Write-Host "   状态：已过期，start/restart 已锁定；activate 输入激活码可解锁，配置已保留" -ForegroundColor Red
    }
    if ($state.provisional) {
        Write-Host "   备注：试用为离线本地暂记，联网后以服务器判定为准" -ForegroundColor Yellow
    }
    Write-Host "   状态文件：$(Get-LicenseStatePath)" -ForegroundColor Gray
    return $true
}

# ── 工具函数 ──────────────────────────────────────────

function Ensure-Tailscale {
    $tailscalePath = Get-Command tailscale -ErrorAction SilentlyContinue
    if (-not $tailscalePath) {
        Write-Host "❌ Tailscale 未安装" -ForegroundColor Red
        Write-Host "请先安装 Tailscale: https://tailscale.com/download" -ForegroundColor Yellow
        return $false
    }
    $status = tailscale status 2>&1
    if ($status -match "100\.") {
        Write-Host "✅ Tailscale 已连接" -ForegroundColor Green
        return $true
    }
    Write-Host "🔄 正在连接 Tailscale..." -ForegroundColor Yellow
    tailscale up 2>&1 | Out-Null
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

function Wait-AoEDaemon {
    param([int]$Timeout = 10)
    $elapsed = 0
    while ($elapsed -lt $Timeout) {
        $status = aoe serve --status 2>&1
        if ($status -match "running|daemon|active") { return $true }
        Start-Sleep -Seconds 1
        $elapsed++
    }
    return $false
}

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

function Get-CurrentPowerShellPath {
    try {
        $path = (Get-Process -Id $PID -ErrorAction Stop).Path
        if (-not [string]::IsNullOrEmpty($path)) { return $path }
    } catch { }
    $pwsh = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($pwsh) { return $pwsh.Source }
    return "powershell"
}

# 后台 token 自动刷新（每 3.5 小时）；授权到期（含宽限）后不再刷新，远程入口自然失效
function Start-TokenRefresh {
    Stop-TokenRefresh
    $statePath = Get-LicenseStatePath
    $graceDays = $script:OfflineGraceDays
    $refreshScript = @"
`$logFile = '$LOG_FILE'
`$statePath = '$statePath'
while (`$true) {
    Start-Sleep -Seconds 12600
    `$allowed = `$true
    try {
        if (Test-Path `$statePath) {
            `$state = Get-Content `$statePath -Raw | ConvertFrom-Json
            if (`$state.leaseExpiresAt) {
                `$expiry = [datetime]::Parse("`$(`$state.leaseExpiresAt)").ToUniversalTime()
                if ([datetime]::UtcNow -gt `$expiry.AddDays($graceDays)) { `$allowed = `$false }
            }
        }
    } catch { }
    if (-not `$allowed) {
        "`$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') 🔒 授权已到期（含离线宽限），停止 token 自动刷新" | Out-File -Append -FilePath `$logFile -Encoding UTF8
        break
    }
    "`$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') 🔄 正在刷新 token..." | Out-File -Append -FilePath `$logFile -Encoding UTF8
    aoe serve --remote --passphrase "`$env:PHONE_CONTROL_PASSPHRASE" --daemon 2>&1 | Out-Null
    "`$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ✅ token 已刷新" | Out-File -Append -FilePath `$logFile -Encoding UTF8
}
"@
    $refreshScript | Out-File -FilePath $REFRESH_SCRIPT_FILE -Encoding UTF8
    # 密码经环境变量传给子进程，不再写入刷新脚本文件
    $env:PHONE_CONTROL_PASSPHRASE = $PASSPHRASE
    $shellPath = Get-CurrentPowerShellPath
    $args = "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$REFRESH_SCRIPT_FILE`""
    if (-not (Test-IsWindowsPlatform)) { $args = "-File `"$REFRESH_SCRIPT_FILE`"" }
    $startParams = @{ FilePath = $shellPath; ArgumentList = $args; PassThru = $true }
    # -WindowStyle 仅 Windows 支持，pwsh on macOS/Linux 传了会报错
    if (Test-IsWindowsPlatform) { $startParams["WindowStyle"] = "Hidden" }
    $proc = Start-Process @startParams
    "$($proc.Id)" | Out-File -FilePath $REFRESH_PID_FILE -Encoding UTF8
    Write-Host "✅ Token 自动刷新已启动（每 3.5 小时）" -ForegroundColor Green
}

function Stop-TokenRefresh {
    if (Test-Path $REFRESH_PID_FILE) {
        $pidText = (Get-Content $REFRESH_PID_FILE -ErrorAction SilentlyContinue | Select-Object -First 1)
        $refreshPid = 0
        if ([int]::TryParse("$pidText".Trim(), [ref]$refreshPid) -and $refreshPid -gt 0) {
            $proc = Get-Process -Id $refreshPid -ErrorAction SilentlyContinue
            if ($proc -and $proc.ProcessName -match "powershell|pwsh") {
                Stop-Process -Id $refreshPid -Force -ErrorAction SilentlyContinue
            }
        }
        Remove-Item $REFRESH_PID_FILE -Force -ErrorAction SilentlyContinue
        return
    }
    # 兼容旧版本：按命令行查找（部分平台/版本取不到 CommandLine，取不到则跳过）
    try {
        Get-Process powershell, pwsh -ErrorAction SilentlyContinue | Where-Object {
            $_.CommandLine -match "phone-control-refresh"
        } | Stop-Process -Force -ErrorAction SilentlyContinue
    } catch { }
}

function Test-TokenRefreshRunning {
    if (Test-Path $REFRESH_PID_FILE) {
        $pidText = (Get-Content $REFRESH_PID_FILE -ErrorAction SilentlyContinue | Select-Object -First 1)
        $refreshPid = 0
        if ([int]::TryParse("$pidText".Trim(), [ref]$refreshPid) -and $refreshPid -gt 0) {
            return ($null -ne (Get-Process -Id $refreshPid -ErrorAction SilentlyContinue))
        }
    }
    return $false
}

function Start-Service {
    # 返回退出码：0 成功，1 启动失败，2 授权锁定
    param([switch]$SkipLicenseCheck)
    if (-not $SkipLicenseCheck) {
        $license = Ensure-License
        if (-not $license.Allowed) { return 2 }
    }

    Write-Host "🚀 手机远程控制服务启动中..." -ForegroundColor Cyan
    Write-Host ""
    if (-not (Ensure-Tailscale)) { return 1 }

    if (-not (Get-Command aoe -ErrorAction SilentlyContinue)) {
        Write-Host "❌ AoE 未安装，请先执行: cargo install aoe" -ForegroundColor Red
        return 1
    }
    Write-Host "🔄 正在启动 AoE daemon..." -ForegroundColor Yellow
    $env:PHONE_CONTROL_PASSPHRASE = $PASSPHRASE
    $aoeParams = @{ FilePath = "aoe"; ArgumentList = "serve --remote --passphrase `"$PASSPHRASE`" --daemon" }
    if (Test-IsWindowsPlatform) { $aoeParams["WindowStyle"] = "Hidden" }
    Start-Process @aoeParams

    if (Wait-AoEDaemon -Timeout 10) {
        Write-Host "✅ AoE daemon 已启动" -ForegroundColor Green
    } else {
        Write-Host "❌ AoE daemon 启动失败" -ForegroundColor Red
        Write-Host "请手动启动: aoe serve --remote --passphrase `"<你的密码>`" --daemon" -ForegroundColor Yellow
        return 1
    }
    Show-ConnectionInfo | Out-Null
    Start-TokenRefresh
    return 0
}

function Stop-Service {
    # 停止服务不受授权锁定影响
    Write-Host "🔄 正在停止服务..." -ForegroundColor Yellow
    if (Get-Command aoe -ErrorAction SilentlyContinue) {
        aoe serve --stop 2>&1 | Out-Null
        Write-Host "✅ AoE daemon 已停止" -ForegroundColor Green
    } else {
        Write-Host "ℹ️  未找到 aoe，跳过 daemon 停止" -ForegroundColor Gray
    }
    Stop-TokenRefresh
    Write-Host "✅ Token 刷新已停止" -ForegroundColor Green
    Write-Host "✅ 服务已停止" -ForegroundColor Green
    return $true
}

function Show-Status {
    Write-Host "📊 服务状态" -ForegroundColor Cyan
    Write-Host ""
    if (Get-Command tailscale -ErrorAction SilentlyContinue) {
        $tailscaleStatus = tailscale status 2>&1
        if ($tailscaleStatus -match "100\.") {
            Write-Host "✅ Tailscale: 已连接" -ForegroundColor Green
        } else {
            Write-Host "❌ Tailscale: 未连接" -ForegroundColor Red
        }
    } else {
        Write-Host "❌ Tailscale: 未安装" -ForegroundColor Red
    }
    if (Get-Command aoe -ErrorAction SilentlyContinue) {
        $aoeStatus = aoe serve --status 2>&1
        if ($aoeStatus -match "running|daemon|active") {
            Write-Host "✅ AoE daemon: 运行中" -ForegroundColor Green
        } else {
            Write-Host "❌ AoE daemon: 未运行" -ForegroundColor Red
        }
    } else {
        Write-Host "❌ AoE daemon: 未安装" -ForegroundColor Red
    }
    if (Test-TokenRefreshRunning) {
        Write-Host "✅ Token 刷新: 运行中" -ForegroundColor Green
    } else {
        Write-Host "❌ Token 刷新: 未运行" -ForegroundColor Red
    }
    Write-Host ""
    Show-LicenseStatus | Out-Null
    Write-Host ""
    return $true
}

function Show-Help {
    Write-Host "用法: .\windows\phone-control.ps1 [命令] [激活码]"
    Write-Host ""
    Write-Host "  start           启动服务（默认；首次运行自动开始 $($script:TrialDays) 天免费试用）"
    Write-Host "  stop            停止服务（不受授权锁定影响）"
    Write-Host "  status          查看服务与授权状态"
    Write-Host "  restart         重启服务（授权到期时锁定，且不会先停掉正在运行的服务）"
    Write-Host "  activate <码>   输入激活码激活本机（也可 -Code <码>，不带码则交互输入）"
    Write-Host "  license-status  查看授权状态（加 -Refresh 向服务器刷新）"
    Write-Host "  deactivate      解绑本机设备（加 -Force 强制清除本机记录）"
    Write-Host "  help            显示本帮助"
    Write-Host ""
    Write-Host "环境变量:"
    Write-Host "  CLAUDE_PHONE_CONTROL_LICENSE_BASE_URL  授权服务器地址覆盖（默认 https://www.imagentx.top）"
    Write-Host "  CLAUDE_PHONE_CONTROL_STATE_DIR         授权状态目录覆盖（默认 %APPDATA%\ClaudePhoneControl）"
    Write-Host "  PHONE_CONTROL_PASSPHRASE               连接密码（优先于 ~/.phone-control.env）"
}

# ── 主程序（被 dot-source 时只加载函数，供测试使用） ──

if ($MyInvocation.InvocationName -ne '.') {
    try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
    if ($PASSPHRASE -eq "000000" -and $Command -in @("start", "restart")) {
        Write-Host "⚠️  当前使用示例密码 000000，请尽快改成你自己的强密码（见 README）。" -ForegroundColor Yellow
    }
    $exitCode = 0
    switch ($Command) {
        "start" { $exitCode = Start-Service }
        "stop" { Stop-Service | Out-Null }
        "status" { Show-Status | Out-Null }
        "restart" {
            # 先过授权门再停服务：锁定状态下不打断正在运行的会话
            $license = Ensure-License
            if (-not $license.Allowed) {
                $exitCode = 2
            } else {
                Stop-Service | Out-Null
                Start-Sleep -Seconds 2
                $exitCode = Start-Service -SkipLicenseCheck
            }
        }
        "activate" {
            if (-not (Invoke-Activate -ActivationCode $Code)) { $exitCode = 1 }
        }
        "license-status" { Show-LicenseStatus -DoRefresh:$Refresh | Out-Null }
        "deactivate" {
            if (-not (Invoke-Deactivate -ForceLocal:$Force)) { $exitCode = 1 }
        }
        "help" { Show-Help }
    }
    exit $exitCode
}
