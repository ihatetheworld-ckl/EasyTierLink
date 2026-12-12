# EasyTierLink

> **macOS ⇄ Windows 低延迟异地串流与 P2P 组网方案**：结合 **EasyTier**（双对称 NAT 端口预测打洞）+ **Apollo**（SudoVDA 隐私虚拟屏）+ **Moonlight**（高刷低延迟硬解）+ **Apple 原生 Liquid Glass 控制面板**，无需公网 IPv4 / 无需自购中转服务器，即可在外远程低延迟玩游戏与办公。

---

## ✨ 核心特性

- **Apple 原生 Liquid Glass macOS 应用（macOS 26+）**：
  - 使用原生 `NavigationSplitView` 悬浮侧边栏、统一玻璃工具栏、`.buttonStyle(.glass)` / `.glassProminent`、`Form(.grouped)`、`Picker(.segmented)` 与顶部 `MenuBarExtra` 状态栏实时延迟显示。
  - 实时读取 `easytier-cli -o json peer`：展示 `P2P / 中继` 链路、UDP/TCP 协议、往返延迟（ms）折线图、丢包率与上下行流量。
  - 一键切换 **Moonlight 码率预设（30M 外网 / 60M 流畅 / 120M 局域网）** 与 **鼠标模式（游戏锁鼠 / 桌面自由）**，一键直连 Windows 桌面或打开 Apollo 管理台。
- **双端对称型 NAT（NAT4）P2P 直连打洞**：
  - 支持递增型对称 NAT（`SymmetricEasyInc`）直接建立 **UDP P2P 直连**，告别海外中继高延迟。
  - Mac 端支持 `--bind-device true` 与直接 IP STUN/协调节点配置，可与本机网络代理软件和平共存。
- **Windows Apollo 隐私虚拟屏与开机自启**：
  - 自动创建匹配 Mac 屏幕比例的无黑边虚拟显示器（SudoVDA），串流时自动熄灭物理屏幕，断开或合盖休眠后自动恢复物理屏。
  - Windows 端内置 `EasyTierAutoStart` 系统级计划任务，开机延迟 15 秒自启、异常退出自动重启。
- **MacBook 刘海屏完美适配**：
  - 避开 Moonlight 在刘海原生全屏分辨率（如 `2560×1664`）下强制禁用独立全屏空间的限制，采用刘海下方安全区（如 `2560×1600`）实现原生三指滑动切换桌面。

---

## 🗂 项目结构

```text
EasyTierLink/
├── Sources/                         # macOS 原生 SwiftUI (Liquid Glass) 源码
│   ├── EasyTierLinkApp.swift        # 主窗口与 MenuBarExtra 菜单栏常驻
│   ├── ContentView.swift            # NavigationSplitView 双栏界面与图表
│   ├── EasyTierService.swift        # 异步 JSON 状态轮询、授权启停与 Moonlight 联动
│   └── Models.swift                 # 节点模型、码率/鼠标枚举
├── build.sh                         # 生成原生深色图标并编译签名 /Applications/EasyTierLink.app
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
   > 详见 [sunshine.conf.example](configs/apollo/sunshine.conf.example)。
2. **部署 EasyTier 并注册开机自启**：
   ```powershell
   .\scripts\windows\install-easytier.ps1 -NetworkName "你的私有网络名" -NetworkSecret "你的强密钥"
   ```
   脚本会自动下载 EasyTier、放行 TCP/UDP 防火墙、清空代理环境变量直连网卡，并注册 `EasyTierAutoStart` 开机自启任务。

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
   或直接从 [Releases](../../releases) 下载预编译的 `EasyTierLink-v1.0.0-macOS-arm64.zip` 解压拖入 `/Applications`。
4. **首次配对**：
   - 在 `EasyTierLink` 中点击右上角 **「连接」**（授权系统管理员权限以创建 `utun` 虚拟网卡）。
   - 打开 Moonlight 添加 `10.144.144.1`，访问 `https://10.144.144.1:47990` 输入 4 位 PIN 码（建议勾选 *Always create virtual display*）。
   - 之后即可直接在 `EasyTierLink` 菜单栏或主界面点击 **「直连桌面」**。

---

## 🛠 常见坑与排障说明

1. **MacBook 刘海屏无法使用原生独立全屏桌面？**
   - Moonlight 对含刘海的完整原生分辨率（例如 `2560×1664`）会强制禁用 `SDL_HINT_VIDEO_MAC_FULLSCREEN_SPACES`，导致画面死盖整个屏幕。请改用刘海下方安全区分辨率（如 `2560×1600`）并保持无边框全屏模式（`windowmode = 1`）。
2. **修改分辨率后画面仍然模糊？**
   - 若只是断开并恢复（resume）挂起的 `Desktop` 会话，Apollo 虚拟屏采集分辨率可能停留在旧值。请在 Moonlight 中对 `Desktop` 执行 **退出应用（Quit）** 后重新启动。
3. **本机同时开启代理软件导致无法 P2P 打洞？**
   - 请在 `~/.local/easytier/start-mac.sh` 中启用 `--bind-device true`，并将 `-p` 节点与 `--stun-servers` 设为真实 IP 地址，绕过 Fake-IP DNS 劫持；Windows 端需在启动脚本中清空 `HTTP_PROXY` / `HTTPS_PROXY`。
4. **常用 Moonlight 快捷键（macOS）**：
   - `Control + Option + Shift + S`：开关左上角实时性能浮窗（分辨率 / FPS / 码率 / 延迟 / 丢包）
   - `Control + Option + Shift + X`：切换全屏 / 窗口
   - `Control + Option + Shift + Q`：退出当前串流（Windows 物理屏将在数秒内自动亮起恢复）

---

## English Overview

**EasyTierLink** is a native macOS 26+ (SwiftUI Liquid Glass) control center and dual-end automation toolkit for ultra-low-latency remote gaming and desktop streaming over **EasyTier** + **Apollo** + **Moonlight**:
- **Native Liquid Glass UI**: Built with `NavigationSplitView`, unified toolbar, `.buttonStyle(.glass)` / `.glassProminent`, grouped `Form`, segmented pickers, live latency sparkline, and `MenuBarExtra`.
- **Dual Symmetric NAT Traversal**: Configures EasyTier (`v2.6.4`) with `--bind-device true` and direct-IP peers/STUN to punch UDP P2P tunnels even behind CGNAT/symmetric NATs.
- **Privacy Virtual Display & Auto-Start**: Configures Apollo (`SudoVDA`) to isolate virtual display sessions and restore physical monitors on disconnect, plus Windows Task Scheduler boot persistence.

## License

[MIT](LICENSE)
