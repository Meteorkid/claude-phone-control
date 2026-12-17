# 📱 Claude Phone Control

**用手机浏览器远程控制你 Mac/Windows 上的 Claude Code。**

基于 [AoE (Agent of Empires)](https://github.com/anthropics/aoe) + [Tailscale Funnel](https://tailscale.com/kb/1243/tailscale-funnel) 实现，一行命令搞定。

> 🎉 **已支持 Windows！** 使用 PowerShell 脚本，完整功能等价于 macOS 版本。

> 下载 · 文档 · 更新：<https://www.imagentx.top/zh/products/claude-phone-control>

## 试用与激活（官方分发版）

官方分发版脚本（macOS / Windows）首次运行 `start` 时自动开始 **7 天免费试用**，无需注册账号。试用或授权到期后，`start` / `restart` 会锁定手机远程控制功能；`stop`、`status`、`activate`、`license-status`、`deactivate` 仍可使用，连接密码等配置与授权记录不会被删除。正在运行的会话不会被强制中断，但授权到期（含离线宽限）后后台不再刷新 token，远程入口会随 token 过期自然失效。

| 操作 | macOS | Windows |
|------|-------|---------|
| 开始试用 / 启动 | `bash macos/phone-control.sh start` | `.\windows\phone-control.ps1 start` |
| 输入激活码 | `bash macos/phone-control.sh activate <激活码>` | `.\windows\phone-control.ps1 activate <激活码>` |
| 查看授权状态 | `bash macos/phone-control.sh license-status` | `.\windows\phone-control.ps1 license-status` |
| 解绑本机设备 | `bash macos/phone-control.sh deactivate` | `.\windows\phone-control.ps1 deactivate` |

- **离线宽限**：授权租约到期后若无法连接授权服务器，最多宽限 3 天；服务器明确拒绝（撤销、试用已用完等）不适用宽限。首次运行恰好离线时，试用会先在本机暂记 7 天，联网后以服务器判定为准。
- **价格（待确认）**：激活码建议价 **¥6.9**，最终价格、购买入口、每码可激活的设备数上限与支持范围以[产品页](https://www.imagentx.top/zh/products/claude-phone-control)为准，本文不构成开售承诺。
- **授权数据**：脚本只向授权服务器发送 `productId`、本机生成的 `deviceId`、计算机名 `deviceName`，激活时另发送激活码，刷新/解绑时另发送 `deviceToken`；不发送连接密码与 Claude Code 会话内容。授权记录保存在 macOS 的 `~/.claude-phone-control/license.json`、Windows 的 `%APPDATA%\ClaudePhoneControl\license.json`，卸载脚本不会删除它（试用记录不随卸载重置）；已激活用户卸载前请先 `deactivate` 解绑以释放设备名额。
- **联调覆盖**：可用环境变量 `CLAUDE_PHONE_CONTROL_LICENSE_BASE_URL` 覆盖授权服务器地址（默认 `https://www.imagentx.top`），`CLAUDE_PHONE_CONTROL_STATE_DIR` 覆盖授权记录目录。脚本内不硬编码任何密钥，激活码也不会落盘保存。
- **退出码**：授权锁定退出码为 `2`，其他启动失败为 `1`，方便开机自启动/计划任务判断。

> **关于 MIT 开源与付费激活（请先读）**：本仓库以 MIT 许可证开源。MIT 允许任何人使用、复制、修改和分发本软件，因此**依法自行修改源码后运行，不受上述试用/激活机制限制**，本项目也不声称能防止修改源码绕过激活。付费激活购买的是官方分发版的使用授权与后续维护支持（具体范围待确认，以产品页为准）；是否付费完全自愿，不付费不影响你按 MIT 条款使用源码的权利。

## 效果

```
$ bash macos/phone-control.sh

🚀 手机远程控制服务启动中...

✅ Tailscale 已连接
✅ AoE daemon 已启动

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  ✅ 服务已启动！
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

📱 手机扫码或点击链接：

████████████████████████████
██ ▄▄▄▄▄ █▀█ █▄▀▄ █ ▄▄▄▄▄ ██
██ █   █ █▀▀▀█ ▀▄█ █ █   █ ██
██ █▄▄▄█ █▀ █▀▀██▄█ █▄▄▄█ ██
██▄▄▄▄▄▄▄█ ▀ █ ▀ █▄█▄▄▄▄▄▄██
██ ▄▄▀▄▀▄▀█▀▄█▀▀▄▄▀▄▄▀▄▄▄▄██
██▄███▄█▄█▀██▄▀▄▄▀▄▀▀▄█▄██▄██
██ ▀▄▄▄▄ █▄▀ ▀█▄▀▄ ▄▄▄ █▀▄▄██
██ █▄▄▄█ █▀▄██▀▄▄ ▄▄▄▄▄▄▄▄▀██
██▄▄▄▄▄▄▄█▄█▄▄█▄▄█▄██▄█▄▄▄██
███████████████████████████████

🔗 https://your-mac.tail1234.ts.net/?token=xxxxxx

🔑 密码: 000000
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
```

手机浏览器打开链接 → 输入密码 → 开始对话。

## 原理

```
手机浏览器 ──HTTPS──▶ Tailscale Funnel ──▶ AoE daemon ──▶ Claude Code (tmux)
```

| 组件 | 作用 |
|------|------|
| **Tailscale** | 提供内网穿透 + HTTPS 入口（`*.ts.net`） |
| **AoE** | 多 agent 会话管理器，通过 tmux 运行 Claude Code |
| **本脚本** | 一键编排以上组件 + 自动刷新 token |

## 完整教程

> 📖 **选择你的操作系统**：本教程包含 macOS 和 Windows 两个版本，请根据你的系统选择对应的部分。

### macOS 用户

#### 第一步：安装依赖

在开始之前，你需要安装以下工具：

```bash
# 1. 安装 Homebrew（如果还没装）
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

# 2. 安装 Tailscale
brew install --cask tailscale

# 3. 安装 Rust（用于编译 AoE）
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
source ~/.cargo/env

# 4. 安装 AoE
cargo install aoe

# 5. 安装 qrencode（可选，用于终端显示二维码）
brew install qrencode
```

### 第二步：配置 Tailscale

1. **启动 Tailscale 并登录**
   ```bash
   # 打开 Tailscale 应用
   open -a Tailscale
   
   # 或者用命令行启动
   sudo tailscale up
   ```
   按照提示登录你的 Tailscale 账号（支持 Google、GitHub 等）。

2. **启用 Tailscale Funnel**
   ```bash
   # 检查 Tailscale 状态
   tailscale status
   
   # 启用 Funnel（需要 sudo）
   sudo tailscale funnel 8080
   ```
   
   > **注意**：Funnel 会为你分配一个固定的 HTTPS 地址（如 `your-mac.tail1234.ts.net`），这个地址可以从外网访问。

3. **验证 Funnel 是否工作**
   ```bash
   # 查看 Funnel 状态
   tailscale funnel status
   ```

### 第三步：配置密码

> ⚠️ **重要**：本仓库中的密码 `000000` 是**示例密码**，仅供演示。**请务必修改为你自己的强密码**。

修改 `macos/phone-control.sh` 文件顶部的密码：

```bash
# 找到这一行（第 11 行）
PASSPHRASE="000000"  # 改成你自己的密码

# 改成你想要的密码，例如：
PASSPHRASE="MySecurePass123"
```

**密码要求**：
- 至少 6 位字符
- 建议包含字母、数字和特殊字符
- 不要使用常见密码（如 `123456`、`password` 等）

### 第四步：首次运行

1. **克隆仓库**
   ```bash
   git clone https://github.com/Meteorkid/phone-control-mac.git
   cd phone-control-mac
   ```

2. **运行脚本**
   ```bash
   bash macos/phone-control.sh
   ```

3. **查看输出**
   脚本会自动：
   - ✅ 检查/启动 Tailscale 连接
   - ✅ 启动 AoE daemon
   - ✅ 显示二维码 + 连接链接
   - ✅ 启动后台 token 自动刷新（每 3.5 小时）

4. **手机连接**
   - 用手机扫描终端中的二维码
   - 或者复制链接到手机浏览器打开
   - 输入你设置的密码
   - 开始和 Claude Code 对话！

### 第五步：日常使用

#### 启动服务
```bash
bash macos/phone-control.sh start
# 或者直接运行（默认就是 start）
bash macos/phone-control.sh
```

#### 停止服务
```bash
bash macos/phone-control.sh stop
```

#### 查看状态
```bash
bash macos/phone-control.sh status
```

#### 重启服务
```bash
bash macos/phone-control.sh restart
```

### 第六步：开机自启动（可选）

如果你想让服务开机自动启动，可以安装为 launchd 服务：

#### 方法一：使用安装脚本（推荐）

```bash
bash install.sh
```

这个脚本会：
- 提示你输入密码
- 保存密码到 `~/.phone-control.env`（安全存储）
- 复制脚本到 `~/phone-control.sh`
- 生成并安装 launchd plist
- 自动加载服务

#### 方法二：手动安装

1. **复制文件**
   ```bash
   # 复制主脚本
   cp phone-control.sh ~/phone-control.sh
   chmod +x ~/phone-control.sh
   
   # 复制 plist
   cp com.meteor.phone-control.plist ~/Library/LaunchAgents/
   ```

2. **修改路径**
   编辑 `~/Library/LaunchAgents/com.meteor.phone-control.plist`，将所有 `/Users/meteor/` 替换为你的用户名。

3. **加载服务**
   ```bash
   launchctl load ~/Library/LaunchAgents/com.meteor.phone-control.plist
   ```

4. **验证服务**
   ```bash
   launchctl list | grep phone-control
   ```

#### 管理服务

```bash
# 查看状态
launchctl list | grep phone-control

# 停止服务
launchctl unload ~/Library/LaunchAgents/com.meteor.phone-control.plist

# 重新加载
launchctl unload ~/Library/LaunchAgents/com.meteor.phone-control.plist
launchctl load ~/Library/LaunchAgents/com.meteor.phone-control.plist
```

---

### Windows 用户

#### 第一步：安装依赖

在开始之前，你需要安装以下工具：

```powershell
# 1. 安装 Tailscale
# 下载并安装: https://tailscale.com/download/windows

# 2. 安装 Rust（用于编译 AoE）
# 下载并安装: https://rustup.rs/

# 3. 安装 AoE
cargo install aoe

# 4. 安装 qrencode（可选，用于终端显示二维码）
# 使用 Chocolatey: choco install qrencode
# 或使用 Scoop: scoop install qrencode
```

#### 第二步：配置 Tailscale

1. **启动 Tailscale 并登录**
   ```powershell
   # 打开 Tailscale 应用
   Start-Process "C:\Program Files\Tailscale\tailscale.exe"
   
   # 或者用命令行启动
   tailscale up
   ```
   按照提示登录你的 Tailscale 账号（支持 Google、GitHub 等）。

2. **启用 Tailscale Funnel**
   ```powershell
   # 检查 Tailscale 状态
   tailscale status
   
   # 启用 Funnel（需要管理员权限）
   tailscale funnel 8080
   ```
   
   > **注意**：Funnel 会为你分配一个固定的 HTTPS 地址（如 `your-pc.tail1234.ts.net`），这个地址可以从外网访问。

3. **验证 Funnel 是否工作**
   ```powershell
   # 查看 Funnel 状态
   tailscale funnel status
   ```

#### 第三步：配置密码

> ⚠️ **重要**：本仓库中的密码 `000000` 是**示例密码**，仅供演示。**请务必修改为你自己的强密码**。

修改 `windows/phone-control.ps1` 文件顶部的密码：

```powershell
# 找到这一行（第 9 行）
$PASSPHRASE = "000000"  # 改成你自己的密码

# 改成你想要的密码，例如：
$PASSPHRASE = "MySecurePass123"
```

**密码要求**：
- 至少 6 位字符
- 建议包含字母、数字和特殊字符
- 不要使用常见密码（如 `123456`、`password` 等）

#### 第四步：首次运行

1. **克隆仓库**
   ```powershell
   git clone https://github.com/Meteorkid/phone-control-mac.git
   cd phone-control-mac
   ```

2. **运行脚本**
   ```powershell
   .\windows\phone-control.ps1
   ```

3. **查看输出**
   脚本会自动：
   - ✅ 检查/启动 Tailscale 连接
   - ✅ 启动 AoE daemon
   - ✅ 显示二维码 + 连接链接
   - ✅ 启动后台 token 自动刷新（每 3.5 小时）

4. **手机连接**
   - 用手机扫描终端中的二维码
   - 或者复制链接到手机浏览器打开
   - 输入你设置的密码
   - 开始和 Claude Code 对话！

#### 第五步：日常使用

##### 启动服务
```powershell
.\windows\phone-control.ps1 start
# 或者直接运行（默认就是 start）
.\windows\phone-control.ps1
```

##### 停止服务
```powershell
.\windows\phone-control.ps1 stop
```

##### 查看状态
```powershell
.\windows\phone-control.ps1 status
```

##### 重启服务
```powershell
.\windows\phone-control.ps1 restart
```

#### 第六步：开机自启动（可选）

如果你想让服务开机自动启动，可以使用安装脚本：

##### 方法一：使用安装脚本（推荐）

```powershell
# 以管理员身份运行 PowerShell
.\windows\install.ps1
```

这个脚本会：
- 提示你输入密码
- 保存密码到 `~\.phone-control.env`（安全存储）
- 复制脚本到 `~\phone-control.ps1`
- 创建 Windows 计划任务实现开机自启动

##### 方法二：手动安装

1. **复制脚本**
   ```powershell
   Copy-Item -Path "phone-control.ps1" -Destination "$env:USERPROFILE\phone-control.ps1"
   ```

2. **创建计划任务**
   ```powershell
   $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-WindowStyle Hidden -ExecutionPolicy Bypass -File `"$env:USERPROFILE\phone-control.ps1`" start"
   $trigger = New-ScheduledTaskTrigger -AtLogOn
   $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
   
   Register-ScheduledTask -TaskName "PhoneControlMac" -Action $action -Trigger $trigger -Settings $settings
   ```

##### 管理服务

```powershell
# 查看任务状态
Get-ScheduledTask -TaskName "PhoneControlMac"

# 手动启动任务
Start-ScheduledTask -TaskName "PhoneControlMac"

# 停止任务
Stop-ScheduledTask -TaskName "PhoneControlMac"

# 删除任务
Unregister-ScheduledTask -TaskName "PhoneControlMac"
```

## 故障排查

### 问题 1：Tailscale 连接超时

**症状**：脚本显示 "❌ Tailscale 连接超时"

**解决方法**：
```bash
# 检查 Tailscale 是否安装
which tailscale

# 检查 Tailscale 状态
tailscale status

# 手动打开 Tailscale
open -a Tailscale

# 重新登录
sudo tailscale up
```

### 问题 2：AoE daemon 启动失败

**症状**：脚本显示 "❌ AoE daemon 启动失败"

**解决方法**：
```bash
# 检查 AoE 是否安装
which aoe

# 手动启动看报错
aoe serve --remote --passphrase "你的密码" --daemon

# 查看 daemon 状态
aoe serve --status
```

### 问题 3：Token 过期 / 页面无法打开

**症状**：手机可以打开链接，但显示 "Token expired"

**原因**：AoE token 有效期 4 小时，脚本会在 3.5 小时后自动刷新。

**解决方法**：
```bash
# 重启服务
bash macos/phone-control.sh restart
```

### 问题 4：二维码不显示

**症状**：终端没有显示二维码

**解决方法**：
```bash
# 安装 qrencode
brew install qrencode

# 验证安装
which qrencode
```

### 问题 5：手机无法访问

**症状**：手机打开链接显示 "无法连接"

**解决方法**：
```bash
# 检查 Tailscale Funnel 状态
tailscale funnel status

# 确保 Mac 和手机都登录了同一个 Tailscale 账号
tailscale status

# 检查防火墙设置
# 系统设置 → 网络 → 防火墙 → 确保没有阻止 Tailscale
```

### 查看日志

```bash
# 查看脚本日志
cat /tmp/phone-control.log

# 实时查看日志
tail -f /tmp/phone-control.log
```

### Windows 故障排查

#### 问题 1：PowerShell 执行策略错误

**症状**：无法运行 `.ps1` 脚本，提示"无法加载文件，因为在此系统上禁止运行脚本"

**解决方法**：
```powershell
# 以管理员身份运行 PowerShell，执行：
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser

# 或者临时允许：
powershell -ExecutionPolicy Bypass -File .\windows\phone-control.ps1
```

#### 问题 2：Tailscale 未安装或未登录

**症状**：脚本显示 "❌ Tailscale 未安装"

**解决方法**：
```powershell
# 检查 Tailscale 是否安装
Get-Command tailscale -ErrorAction SilentlyContinue

# 如果未安装，下载安装：
Start-Process "https://tailscale.com/download/windows"

# 安装后登录：
tailscale up
```

#### 问题 3：AoE daemon 启动失败

**症状**：脚本显示 "❌ AoE daemon 启动失败"

**解决方法**：
```powershell
# 检查 AoE 是否安装
Get-Command aoe -ErrorAction SilentlyContinue

# 手动启动看报错
aoe serve --remote --passphrase "你的密码" --daemon

# 查看 daemon 状态
aoe serve --status
```

#### 问题 4：权限不足

**症状**：无法创建计划任务或启动服务

**解决方法**：
```powershell
# 以管理员身份运行 PowerShell
# 右键点击 PowerShell 图标 → "以管理员身份运行"
```

#### 问题 5：Windows Defender 防火墙阻止

**症状**：手机无法访问

**解决方法**：
```powershell
# 检查防火墙规则
Get-NetFirewallRule | Where-Object {$_.DisplayName -like "*Tailscale*"}

# 允许 Tailscale 通过防火墙
New-NetFirewallRule -DisplayName "Tailscale" -Direction Inbound -Program "C:\Program Files\Tailscale\tailscale.exe" -Action Allow
```

### Windows 查看日志

```powershell
# 查看脚本日志
Get-Content "$env:TEMP\phone-control.log"

# 实时查看日志
Get-Content "$env:TEMP\phone-control.log" -Wait
```

## 安全提示

> ⚠️ **重要**：本仓库中的密码 `000000` 是**示例密码**，仅供演示。**请务必修改为你自己的强密码**。

### 安全最佳实践

1. **密码安全**
   - 使用强密码（至少 8 位，包含大小写字母、数字和特殊字符）
   - 不要使用常见密码
   - 定期更换密码

2. **网络安全**
   - Tailscale Funnel 提供 HTTPS 加密传输
   - 建议在受信任的网络环境下使用
   - 避免在公共 Wi-Fi 下使用敏感操作

3. **访问控制**
   - 只和信任的人分享连接链接
   - 定期检查谁在使用你的服务
   - 如果怀疑泄露，立即修改密码并重启服务

4. **代码安全**
   - **不要把密码硬编码到公开仓库**——fork 后记得改
   - 使用环境变量存储敏感信息
   - 定期更新依赖（Tailscale、AoE）

5. **监控建议**
   - 定期查看 `/tmp/phone-control.log` 日志
   - 注意异常的连接请求
   - 如果发现异常，立即停止服务并修改密码

## 文件结构

```
claude-phone-control/
├── macos/                                 # macOS 专用文件
│   ├── phone-control.sh                   # 主脚本（启动、停止、状态查看）
│   ├── install.sh                         # 一键安装脚本
│   ├── uninstall.sh                       # 一键卸载脚本
│   └── com.meteor.phone-control.plist     # launchd 配置（开机自启动）
├── windows/                               # Windows 专用文件
│   ├── phone-control.ps1                  # 主脚本（PowerShell 版本）
│   ├── install.ps1                        # 一键安装脚本
│   └── uninstall.ps1                      # 一键卸载脚本
├── tests/                                 # 授权逻辑测试（Mock API，不访问生产服务器）
│   ├── Test-License.ps1                   # PowerShell 测试（5.1 / pwsh 7）
│   └── test-license.sh                    # Bash 测试
├── docs/                                  # 文档资源
│   └── images/                            # 图片资源
├── examples/                              # 示例配置
├── .gitignore                             # Git 忽略配置
├── LICENSE                                # MIT 许可证
└── README.md                              # 本文档
```

## 高级配置

### 自定义端口

如果你想修改 AoE 使用的端口，可以编辑 `macos/phone-control.sh`：

```bash
# 找到这一行
aoe serve --remote --passphrase "$PASSPHRASE" --daemon

# 修改为（例如使用 9090 端口）
aoe serve --remote --port 9090 --passphrase "$PASSPHRASE" --daemon
```

### 多用户支持

如果需要支持多个用户使用不同的密码，可以修改脚本支持环境变量：

```bash
# 在 phone-control.sh 中修改密码读取逻辑
if [ -n "$PHONE_CONTROL_PASSPHRASE" ]; then
    PASSPHRASE="$PHONE_CONTROL_PASSPHRASE"
else
    PASSPHRASE="你的默认密码"
fi
```

然后在启动时设置环境变量：
```bash
PHONE_CONTROL_PASSPHRASE="用户A的密码" bash macos/phone-control.sh
```

### 自定义 Tailscale Funnel

如果你有多个 Tailscale 账号或需要自定义 Funnel 配置：

```bash
# 指定 Funnel 端口
sudo tailscale funnel --bg 8080

# 查看 Funnel 状态
tailscale funnel status
```

## 卸载

### macOS 卸载

#### 使用卸载脚本（推荐）

```bash
bash uninstall.sh
```

#### 手动卸载

```bash
# 1. 停止服务
bash macos/phone-control.sh stop

# 2. 卸载 launchd 服务
launchctl unload ~/Library/LaunchAgents/com.meteor.phone-control.plist

# 3. 删除文件
rm ~/phone-control.sh
rm ~/Library/LaunchAgents/com.meteor.phone-control.plist
rm ~/.phone-control.env

# 4. （可选）卸载依赖
cargo uninstall aoe
brew uninstall qrencode
```

### Windows 卸载

#### 使用卸载脚本（推荐）

```powershell
# 以管理员身份运行 PowerShell
.\windows\uninstall.ps1
```

#### 手动卸载

```powershell
# 1. 停止服务
.\windows\phone-control.ps1 stop

# 2. 删除计划任务
Unregister-ScheduledTask -TaskName "PhoneControlMac" -Confirm:$false

# 3. 删除文件
Remove-Item -Path "$env:USERPROFILE\phone-control.ps1" -Force
Remove-Item -Path "$env:USERPROFILE\.phone-control.env" -Force
Remove-Item -Path "$env:TEMP\phone-control-refresh.ps1" -Force

# 4. （可选）卸载依赖
cargo uninstall aoe
```

## 参考

- [AoE - Agent of Empires](https://github.com/anthropics/aoe)
- [Tailscale Funnel](https://tailscale.com/kb/1243/tailscale-funnel)
- [qrencode](https://github.com/fukuchi/libqrencode)
- [launchd 手册 (macOS)](https://www.manpagez.com/man/5/launchd/)
- [PowerShell 计划任务 (Windows)](https://learn.microsoft.com/en-us/powershell/module/scheduledtasks/)

## License

MIT。试用/激活机制只作用于官方分发版脚本的默认行为；按 MIT 条款自行修改源码运行不受其限制，详见上文「试用与激活」。

运行授权测试（离线 Mock，不访问生产服务器）：

```powershell
powershell -ExecutionPolicy Bypass -File tests\Test-License.ps1
```

```bash
bash tests/test-license.sh
```
