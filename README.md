# 📱 Phone Control Mac

**用手机浏览器远程控制你 Mac 上的 Claude Code。**

基于 [AoE (Agent of Empires)](https://github.com/anthropics/aoe) + [Tailscale Funnel](https://tailscale.com/kb/1243/tailscale-funnel) 实现，一行命令搞定。

## 效果

```
$ bash phone-control.sh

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

🔑 密码: 599975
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

## 前置条件

- macOS（Apple Silicon 或 Intel）
- [Tailscale](https://tailscale.com/download) 已安装并登录
- [AoE](https://github.com/anthropics/aoe) 已安装（`cargo install aoe`）
- [qrencode](https://github.com/fukuchi/libqrencode)（可选，用于终端显示二维码）

```bash
# 安装依赖
brew install tailscale qrencode
cargo install aoe
```

## 快速开始

### 一键启动

```bash
bash phone-control.sh
```

脚本会自动：
1. 检查/启动 Tailscale 连接
2. 启动 AoE daemon
3. 显示二维码 + 连接链接
4. 启动后台 token 自动刷新（每 3.5 小时）

### 子命令

| 命令 | 说明 |
|------|------|
| `bash phone-control.sh start` | 启动服务（默认） |
| `bash phone-control.sh stop` | 停止所有服务 |
| `bash phone-control.sh status` | 查看当前状态 |
| `bash phone-control.sh restart` | 重启服务 |

## 开机自启动（launchd）

将 plist 安装为 launchd 服务，开机登录后自动运行：

```bash
# 安装（需要修改 plist 中的路径）
cp com.meteor.phone-control.plist ~/Library/LaunchAgents/
launchctl load ~/Library/LaunchAgents/com.meteor.phone-control.plist

# 查看状态
launchctl list | grep phone-control

# 卸载
launchctl unload ~/Library/LaunchAgents/com.meteor.phone-control.plist
```

> **注意**：安装前请修改 plist 中 `/Users/meteor/phone-control.sh` 为你的实际路径。

## 自动化安装

```bash
bash install.sh
```

一键完成：复制脚本 + 安装 plist + 加载服务。

## 配置

修改脚本顶部的变量：

```bash
PASSPHRASE="599975"  # 连接密码，改成你自己的
```

## 故障排查

### Tailscale 连接超时

```bash
# 检查 Tailscale 状态
tailscale status

# 手动打开 Tailscale
open -a Tailscale
```

### AoE daemon 启动失败

```bash
# 手动启动看报错
aoe serve --remote --passphrase "599975" --daemon

# 查看 daemon 状态
aoe serve --status
```

### Token 过期 / 页面无法打开

AoE token 有效期 4 小时。脚本会在 3.5 小时后自动刷新。如果仍然过期：

```bash
bash phone-control.sh restart
```

### 查看日志

```bash
cat /tmp/phone-control.log
```

## 安全提示

- **不要把密码硬编码到公开仓库**——fork 后记得改
- Tailscale Funnel 提供 HTTPS 加密传输
- AoE token 是随机 hex，有有效期限制
- 建议在受信任的网络环境下使用

## 文件结构

```
phone-control-mac/
├── phone-control.sh                      # 主脚本
├── com.meteor.phone-control.plist         # launchd 配置
├── install.sh                             # 一键安装脚本
└── README.md
```

## 参考

- [AoE - Agent of Empires](https://github.com/anthropics/aoe)
- [Tailscale Funnel](https://tailscale.com/kb/1243/tailscale-funnel)
- [qrencode](https://github.com/fukuchi/libqrencode)

## License

MIT
