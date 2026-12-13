# EasyTierLink

> **macOS ⇄ Windows 低延迟异地串流 & AI 算力协同桥**：结合 **EasyTier**（双对称 NAT 端口预测打洞）+ **Apollo**（SudoVDA 隐私虚拟屏）+ **Moonlight**（高刷低延迟硬解）+ **MCP 算力桥接** + **Apple 原生 Liquid Glass 控制面板**，无需公网 IPv4 / 无需中转服务器，既能随时低延迟远程串流玩游戏，也能让 Codex / Antigravity 自动将重型构建、测试与容器任务卸载到 Windows/WSL2。

---

## ✨ 核心特性

- **Apple 原生 Liquid Glass 控制面板（macOS 26+）**：
  - 使用原生 `NavigationSplitView` 悬浮侧边栏、统一玻璃工具栏、`.buttonStyle(.glass)` / `.glassProminent`、`Form(.grouped)`、`Picker(.segmented)` 与顶部 `MenuBarExtra` 实时延迟显示。
  - **四栏视图**：实时链路概览、**Mac ↔ Windows 算力桥接**、Moonlight 串流调优、EasyTier 网络节点。
- **一次性触控 ID 授权 + 后续全程免密（`v1.1.0+`）**：
  - 首次点击连接时在应用内通过原生 `NSAppleScript` 弹窗触发 **Touch ID / 密码**授权，自动部署 root 所有的 `/Library/Application Support/EasyTierLink/`、最小权限受控脚本 `/usr/local/libexec/easytierlink-helper` 与经 `visudo -cf` 校验的 `/etc/sudoers.d/easytierlink`。
  - 之后所有连接、断开与 Agent 自动拉起操作均无需再输入密码，也可在界面中一键同步配置或移除免密组件。
- **Mac ↔ Windows AI 算力桥接与智能选路（`v2.0.0`）**：
  - **智能路由 CLI（`bridge/etlink.py`）**：可作为 SSH `ProxyCommand` (`Host win-bridge`)，优先对局域网做真实 `SSH-2.0-` 协议头探测（避开代理软件虚拟网卡假连通），不可达时自动无感拉起 EasyTier P2P 隧道。
  - **节能自适应**：Agent 自动拉起的 EasyTier 会在无活动 SSH、后台任务、端口隧道且未运行 Moonlight 时，按设定阈值（默认 15 分钟）自动断开。
  - **零依赖 stdio MCP Server（`bridge/easytierlink_mcp.py`）**：基于 macOS 系统自带 `/usr/bin/python3` 标准库实现，同时兼容 **Codex** 与 **Antigravity**，提供 7 个工具：
    - `bridge_status`：双端内存 / CPU / 压力 / WSL2 / 路由联合感知
    - `bridge_connect`：自动内网直连或拉起 EasyTier P2P
    - `bridge_sync_push` / `bridge_sync_pull`：基于清单增量同步（自动跳过 `.git`、`node_modules`、`.venv`、`target` 等），采用握手门控与哨兵封装避开 Windows Shell `AutoRun` 干扰
    - `bridge_exec` / `bridge_job_status`：默认卸载至 **WSL2 (`Ubuntu-24.04`)**，支持前后台执行与原生 Windows (`.NET`/GPU) 切换
    - `bridge_tunnel`：将 Windows/WSL2 服务端口映射回 Mac `127.0.0.1`
- **双端对称型 NAT P2P 打洞 + Apollo 隐私虚拟屏 + 刘海屏适配**：
  - `--bind-device true` + 直连 IP STUN 穿透，与本机代理工具和平共存；
  - SudoVDA 隐私虚拟屏串流时自动熄灭 Windows 物理屏、断开恢复，并针对 MacBook 刘海安全区（如 `2560×1600`）启用原生全屏空间切换。

---

## 🗂 项目结构

```text
EasyTierLink/
├── Sources/                         # macOS 原生 SwiftUI (Liquid Glass) 源码
│   ├── EasyTierLinkApp.swift        # 主窗口与 MenuBarExtra 菜单栏常驻
│   ├── ContentView.swift            # 四栏视图（含「算力桥接」双端监控与调度开关）
│   ├── EasyTierService.swift        # 原生 Touch ID 授权、状态轮询、空闲回收与 Moonlight 联动
│   └── Models.swift                 # 节点、桥接状态、双端负载与任务/隧道数据模型
├── bridge/                          # Mac <-> Windows 算力桥接核心（Python 3.9+ 零依赖）
│   ├── etlink.py                    # 智能选路、SSH ProxyCommand、增量同步、双端遥测与空闲断开
│   └── easytierlink_mcp.py          # 标准 stdio MCP Server（接入 Codex & Antigravity）
├── build.sh                         # 生成原生图标、打包 bridge 资源并编译签名 .app
├── configs/
│   └── apollo/
│       └── sunshine.conf.example    # Apollo 隐私虚拟屏推荐配置模板
├── scripts/
│   ├── windows/
│   │   ├── install-apollo.ps1       # Windows 一键安装 Apollo + 隐私屏配置
│   │   ├── install-easytier.ps1     # Windows 一键部署 EasyTier + 防火墙 + 开机自启
│   │   └── run-easytier.ps1.example # Windows 无代理启动模板
│   └── macos/
│       ├── setup-easytier-mac.sh    # macOS 一键安装 EasyTier 并生成 start-mac.sh
│       └── tune-moonlight.sh        # Moonlight 低延迟 + 刘海屏安全区调优脚本
├── LICENSE
└── README.md
```

---

## 🚀 快速开始

### 1. Windows 被控端部署（管理员 PowerShell）

1. **安装并配置 Apollo 隐私屏**：
   ```powershell
   .\scripts\windows\install-apollo.ps1 -WebUser "admin" -WebPassword "你的强密码"
   ```
2. **部署 EasyTier 并注册开机自启**：
   ```powershell
   .\scripts\windows\install-easytier.ps1 -NetworkName "你的私有网络名" -NetworkSecret "你的强密钥"
   ```
3. **（算力桥接必选）启用 OpenSSH 公钥免密与 WSL2**：
   - 将 Mac 公钥加入 `C:\ProgramData\ssh\administrators_authorized_keys` 并收紧 `Administrators` / `SYSTEM` ACL。
   - 创建隔离工作区 `E:\RemoteWork`，并在 WSL2 (`Ubuntu-24.04`) 中确保 `python3`、`tar`、`mkdir -p /root/remote-work` 就绪。

---

### 2. Mac 主控端部署

1. **安装 Moonlight 并写入低延迟调优参数**：
   ```zsh
   brew install --cask moonlight
   ./scripts/macos/tune-moonlight.sh 30000 2560 1600 60
   ```
2. **安装 EasyTier CLI 并生成启动脚本**（与 Windows 使用相同的网络名和密钥）：
   ```zsh
   ./scripts/macos/setup-easytier-mac.sh "你的私有网络名" "你的强密钥" "10.144.144.2"
   ```
3. **编译并安装 EasyTierLink.app**（需 macOS 26+ 及 Xcode / Swift 6.2+）：
   ```zsh
   ./build.sh
   open -a /Applications/EasyTierLink.app
   ```
   或直接从 [Releases](../../releases) 下载预编译的 `EasyTierLink-v2.0.0-macOS-arm64.zip` 解压拖入 `/Applications`。
4. **配置智能 SSH 与双 Agent MCP 接入**：
   ```zsh
   mkdir -p ~/.local/bin
   ln -sf "/Applications/EasyTierLink.app/Contents/Resources/bridge/etlink.py" ~/.local/bin/etlink
   ~/.local/bin/etlink config --lan-host "你的Windows内网IP" --ssh-user "你的Windows用户名" --auto-connect true --auto-disconnect true --idle-minutes 15
   ```
   - 在 `~/.ssh/config` 中配置 `Host win-bridge` 使用 `ProxyCommand /usr/bin/python3 /path/to/etlink.py proxy`。
   - 在 `~/.codex/config.toml` 或 `~/.gemini/config/mcp_config.json` 中注册 `/usr/bin/python3 .../easytierlink_mcp.py` 即可让 Codex / Antigravity 自动调度 Windows 算力。
5. **首次免密授权与配对**：
   - 打开 `EasyTierLink` 点击 **「连接」** 或 **「网络节点 → 立即启用免密授权」**，通过触控 ID 完成一次性授权。
   - 打开 Moonlight 添加 `10.144.144.1` 并配对，之后可直接在 `EasyTierLink` 主界面或菜单栏点击 **「直连桌面」**。

---

## 🛠 常见坑与排障说明

1. **MacBook 刘海屏无法使用原生独立全屏桌面？**
   - Moonlight 对含刘海的完整原生分辨率会强制禁用原生桌面空间。请使用刘海下方安全区分辨率（如 `2560×1600`）并保持无边框全屏模式（`windowmode = 1`）。
2. **同局域网判定被代理 TUN 干扰？**
   - 代理软件的 TUN 模式可能对内网未连通 IP 伪造 TCP 握手。`etlink.py` 通过读取真实 `SSH-` 服务端 Banner 避免误判，无需关闭本机代理。
3. **Windows 终端有自启动代理输出影响二进制传输？**
   - `etlink.py` 采用随机哨兵封装命令输出、Ready 握手门控 Base64 推送与哨兵 Base64 拉回，不依赖 `sftp-server` 干净输出，无需改动 Windows 现有代理环境。
4. **常用 Moonlight 快捷键（macOS）**：
   - `Control + Option + Shift + S`：开关左上角实时性能浮窗
   - `Control + Option + Shift + X`：切换全屏 / 窗口
   - `Control + Option + Shift + Q`：退出当前串流（Windows 物理屏数秒内自动亮起恢复）

---

## English Overview

**EasyTierLink** is a native macOS 26+ (SwiftUI Liquid Glass) control center and **Mac ⇄ Windows Compute & Streaming Bridge** powered by **EasyTier**, **Apollo** (`SudoVDA`), **Moonlight**, and a zero-dependency **MCP server**:
- **One-Time Touch ID Authorization**: Installs a scoped root helper (`/usr/local/libexec/easytierlink-helper`) and `visudo`-verified sudoers rule on first connect; all future tunnel toggles and agent auto-wakes run passwordlessly.
- **Smart Route + Auto-Wake / Idle-Disconnect**: Prefers real LAN via SSH banner probing and seamlessly wakes EasyTier P2P when away, auto-disconnecting when idle and no Moonlight stream or SSH job is active.
- **Codex & Antigravity MCP Compute Offload**: Exposes `bridge_status`, `bridge_connect`, `bridge_sync_push`, `bridge_exec`, `bridge_job_status`, `bridge_sync_pull`, and `bridge_tunnel` to offload Docker, full builds, E2E tests, and heavy workloads to Windows/WSL2.

## License

[MIT](LICENSE)
