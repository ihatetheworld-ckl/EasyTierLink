import SwiftUI

struct ContentView: View {
    @Bindable var service: EasyTierService
    @State private var selectedTab: SidebarTab = .overview

    var body: some View {
        NavigationSplitView {
            List(SidebarTab.allCases, selection: $selectedTab) { tab in
                Label(tab.rawValue, systemImage: tab.symbol)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                sidebarFooter
            }
            .navigationSplitViewColumnWidth(min: 165, ideal: 178, max: 205)
        } detail: {
            detailContent
                .navigationTitle(detailTitle)
                .navigationSubtitle(detailSubtitle)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await service.toggleConnection() }
                } label: {
                    HStack(spacing: 6) {
                        if service.isTransitioning {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Circle()
                                .fill(statusColor)
                                .frame(width: 8, height: 8)
                        }
                        Text(service.phase == .disconnected ? "连接" : "已连接")
                    }
                }
                .buttonStyle(.glass)
                .disabled(service.isTransitioning)
                .help(service.phase == .disconnected ? "启动 EasyTier 隧道" : "断开 EasyTier 隧道")

                Button {
                    Task { await service.launchMoonlight(directDesktop: true) }
                } label: {
                    Label("直连桌面", systemImage: "play.fill")
                }
                .buttonStyle(.glassProminent)
            }
        }
    }

    private var detailTitle: String {
        switch selectedTab {
        case .overview: "实时链路概览"
        case .bridge: "Mac ↔ Windows 算力桥接"
        case .stream: "Moonlight 串流调优"
        case .nodes: "EasyTier 网络节点"
        }
    }

    private var detailSubtitle: String {
        if let msg = service.statusMessage, !msg.isEmpty {
            return msg
        }
        return "\(service.targetHostName) · \(service.targetIP)"
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(service.phase.label)
                    .font(.caption.weight(.medium))
            }
            Text(service.targetIP)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selectedTab {
        case .overview:
            overviewView
        case .bridge:
            bridgeView
        case .stream:
            streamView
        case .nodes:
            nodesView
        }
    }

    // MARK: - 1. Overview

    private var overviewView: some View {
        Form {
            Section {
                HStack(alignment: .bottom, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("端到端往返延迟")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(latencyNumberText)
                                .font(.system(size: 46, weight: .light))
                                .monospacedDigit()
                                .foregroundStyle(latencyColor)
                            Text("ms")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    LatencySparkline(samples: service.latencyHistory, tint: latencyColor)
                        .frame(width: 190, height: 48)
                }
                .padding(.vertical, 6)
            }

            Section("链路状态") {
                LabeledContent("穿透模式") {
                    Text(linkModeText)
                        .foregroundStyle(service.phase == .p2pConnected ? .green : .secondary)
                }
                LabeledContent("实时丢包") {
                    Text(service.windowsPeer?.lossRate ?? "—")
                        .monospacedDigit()
                }
                LabeledContent("接收 / 发送") {
                    Text(trafficText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                LabeledContent("当前串流规格") {
                    Text("2560×1600 · 60Hz · \(service.selectedBitrate.shortLabel) · \(service.selectedMouseMode.title)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Section("快捷操作") {
                HStack(spacing: 10) {
                    Button("打开 Moonlight") {
                        Task { await service.launchMoonlight(directDesktop: false) }
                    }
                    .buttonStyle(.glass)

                    Button("Apollo 管理台") {
                        service.openApolloWebUI()
                    }
                    .buttonStyle(.glass)

                    Button("复制 IP") {
                        service.copyTargetIP()
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 2. Compute Bridge

    private var bridgeView: some View {
        let autoConnectBinding = Binding<Bool>(
            get: { service.autoConnectEnabled },
            set: { newVal in
                Task {
                    await service.updateBridgeSettings(
                        autoConnect: newVal,
                        autoDisconnect: service.autoDisconnectEnabled,
                        idleMinutes: service.idleDisconnectMinutes
                    )
                }
            }
        )
        let autoDisconnectBinding = Binding<Bool>(
            get: { service.autoDisconnectEnabled },
            set: { newVal in
                Task {
                    await service.updateBridgeSettings(
                        autoConnect: service.autoConnectEnabled,
                        autoDisconnect: newVal,
                        idleMinutes: service.idleDisconnectMinutes
                    )
                }
            }
        )
        let idleMinutesBinding = Binding<Int>(
            get: { service.idleDisconnectMinutes },
            set: { newVal in
                Task {
                    await service.updateBridgeSettings(
                        autoConnect: service.autoConnectEnabled,
                        autoDisconnect: service.autoDisconnectEnabled,
                        idleMinutes: newVal
                    )
                }
            }
        )

        return Form {
            Section("连接通道与双端负载") {
                LabeledContent("当前 SSH 通道") {
                    Text(bridgeRouteText)
                        .foregroundStyle(bridgeRouteColor)
                        .monospacedDigit()
                }

                if let mac = service.bridgeStatus?.mac {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Mac 本机内存 (16 GB)")
                            Spacer()
                            Text(String(format: "已用 %.1f / %.0f GB · Swap %.0f MB · 压力 %@", mac.usedGb, mac.totalGb, mac.swapUsedMb, pressureLabel(mac.pressureLevel)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        ProgressView(value: min(max(mac.usedGb / max(mac.totalGb, 1), 0), 1))
                            .tint(mac.pressureLevel == "high" ? .orange : .blue)
                    }
                }

                if let win = service.bridgeStatus?.windows {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Windows 算力端 (\(Int(win.ramTotalGb.rounded())) GB)")
                            Spacer()
                            Text(String(format: "可用 %.1f GB · CPU %d%% · WSL2 %@", win.ramFreeGb, win.cpuLoadPercent ?? 0, win.wslRunning ? "运行中" : "待命"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        ProgressView(value: min(max(win.ramUsedGb / max(win.ramTotalGb, 1), 0), 1))
                            .tint(.green)
                    }
                } else {
                    LabeledContent("Windows 算力端", value: "点击「探测双端负载」获取 32GB / WSL2 实时状态")
                }

                HStack {
                    Button {
                        Task { await service.refreshBridgeStatus(includeWindows: true) }
                    } label: {
                        HStack(spacing: 6) {
                            if service.isRefreshingBridge {
                                ProgressView().controlSize(.small)
                            }
                            Text("探测双端负载")
                        }
                    }
                    .buttonStyle(.glass)
                    .disabled(service.isRefreshingBridge)

                    if let winErr = service.bridgeStatus?.windowsError, !winErr.isEmpty {
                        Text(winErr)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Section("Agent 接入状态") {
                let integrations = service.bridgeStatus?.integrations
                LabeledContent("SSH 公钥免密 (win-bridge)") {
                    statusBadge(integrations?.sshKeyReady == true, yes: "已就绪", no: "未配置")
                }
                LabeledContent("免密自动拉起 (Helper)") {
                    statusBadge(integrations?.helperInstalled == true || service.isHelperInstalled, yes: "已授权", no: "需先在网络节点授权")
                }
                LabeledContent("Codex MCP (easytierlink_bridge)") {
                    statusBadge(integrations?.codexMcpRegistered == true, yes: "已注册", no: "未注册")
                }
                LabeledContent("Antigravity MCP (easytierlink_bridge)") {
                    statusBadge(integrations?.antigravityMcpRegistered == true, yes: "已注册", no: "未注册")
                }
            }

            Section("智能调度与节能") {
                Toggle("异地时允许 Agent 自动拉起 EasyTier", isOn: autoConnectBinding)
                Toggle("空闲且无任务/串流时自动断开 EasyTier", isOn: autoDisconnectBinding)
                if service.autoDisconnectEnabled {
                    Picker("空闲断开阈值", selection: idleMinutesBinding) {
                        Text("5 分钟").tag(5)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("60 分钟").tag(60)
                    }
                }
            }

            Section("卸载任务与端口隧道") {
                let active = service.bridgeStatus?.activeJobs ?? []
                let recent = service.bridgeStatus?.recentJobs ?? []
                let tunnels = service.bridgeStatus?.activeTunnels ?? []

                if active.isEmpty && recent.isEmpty && tunnels.isEmpty {
                    Text("当前无进行中或最近卸载的 Windows 任务。在 Codex / Antigravity 中执行重型构建、测试或容器任务时将自动调度。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(active) { job in
                        jobRow(job, isActive: true)
                    }
                    ForEach(recent) { job in
                        jobRow(job, isActive: false)
                    }
                    ForEach(tunnels) { t in
                        HStack {
                            Circle().fill(Color.blue).frame(width: 7, height: 7)
                            Text("端口隧道 127.0.0.1:\(t.localPort) → \(t.host):\(t.remotePort)")
                                .monospacedDigit()
                            Spacer()
                            Text(t.route.uppercased())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !tunnels.isEmpty {
                        Button("关闭全部隧道") {
                            Task { await service.closeAllBridgeTunnels() }
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func statusBadge(_ ok: Bool, yes: String, no: String) -> some View {
        Text(ok ? yes : no)
            .foregroundStyle(ok ? .green : .secondary)
    }

    private func jobRow(_ job: BridgeJobRecord, isActive: Bool) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(isActive ? Color.orange : (job.status == "completed" ? Color.green : Color.red))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(job.project) · \(job.command)")
                    .lineLimit(1)
                Text("\(job.target.uppercased()) · \(job.route.uppercased())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isActive {
                Text("运行中")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if let ms = job.elapsedMs {
                Text(String(format: "%.1fs", ms / 1000.0))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var bridgeRouteText: String {
        guard let r = service.bridgeStatus?.route else { return "检测中" }
        switch r.route {
        case "lan":
            if let rtt = r.rttMs {
                return String(format: "局域网直连 (%@ · %.1f ms)", r.host ?? "LAN", rtt)
            }
            return "局域网直连 (\(r.host ?? "LAN"))"
        case "easytier":
            if let rtt = r.rttMs {
                return String(format: "EasyTier P2P (%@ · %.0f ms)", r.host ?? "10.144.144.1", rtt)
            }
            return "EasyTier P2P (\(r.host ?? "10.144.144.1"))"
        default:
            return service.autoConnectEnabled ? "待机（Agent 用时自动拉起）" : "未连通"
        }
    }

    private var bridgeRouteColor: Color {
        switch service.bridgeStatus?.route.route {
        case "lan", "easytier": .green
        default: .secondary
        }
    }

    private func pressureLabel(_ level: String) -> String {
        switch level {
        case "high": "高"
        case "medium": "中"
        default: "低"
        }
    }

    // MARK: - 3. Stream Tuning

    private var streamView: some View {
        let bitrateBinding = Binding<BitratePreset>(
            get: { service.selectedBitrate },
            set: { service.updateBitrate($0) }
        )
        let mouseBinding = Binding<MouseMode>(
            get: { service.selectedMouseMode },
            set: { service.updateMouseMode($0) }
        )

        return Form {
            Section("Moonlight 实时预设") {
                Picker("串流码率", selection: bitrateBinding) {
                    ForEach(BitratePreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.segmented)

                Picker("鼠标模式", selection: mouseBinding) {
                    ForEach(MouseMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("低延迟与隐私屏状态") {
                LabeledContent("目标画面规格", value: "2560×1600 · 60Hz")
                LabeledContent("低延迟模式", value: "已关闭 VSync 与 Frame Pacing")
                LabeledContent("Windows 隐私虚拟屏", value: "自动创建虚拟屏并熄灭物理屏")
            }

            Section("连接目标") {
                TextField("Windows EasyTier IP", text: $service.targetIP)
                    .monospacedDigit()
                TextField("Windows 节点名称", text: $service.targetHostName)
                HStack {
                    Spacer()
                    Button("同步目标地址到 Moonlight") {
                        service.syncTargetHostToMoonlight()
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 3. Nodes

    private var nodesView: some View {
        Form {
            if service.peers.isEmpty {
                Section("节点列表") {
                    Text("EasyTier 当前未运行，点击工具栏「连接」即可自动穿透并建立 P2P。")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("设备节点") {
                    ForEach(service.devicePeers) { peer in
                        peerRow(peer)
                    }
                }

                if !service.publicPeers.isEmpty {
                    Section("公共协调节点") {
                        ForEach(service.publicPeers) { peer in
                            peerRow(peer)
                        }
                    }
                }
            }

            Section("免密授权") {
                LabeledContent("免密连接组件") {
                    Text(service.isHelperInstalled ? "已启用（连接与断开无需再验证）" : "未启用（首次连接时授权一次）")
                        .foregroundStyle(service.isHelperInstalled ? .green : .secondary)
                }

                HStack(spacing: 10) {
                    if service.isHelperInstalled {
                        Button("同步最新配置") {
                            Task { await service.installPasswordlessHelper() }
                        }
                        .buttonStyle(.glass)
                        .disabled(service.isTransitioning)

                        Button("移除免密授权") {
                            Task { await service.uninstallPasswordlessHelper() }
                        }
                        .buttonStyle(.glass)
                        .disabled(service.isTransitioning)
                    } else {
                        Button("立即启用免密授权") {
                            Task { await service.installPasswordlessHelper() }
                        }
                        .buttonStyle(.glass)
                        .disabled(service.isTransitioning)
                    }
                }
            }

            Section {
                HStack(spacing: 10) {
                    Button("立即刷新") {
                        Task { await service.refreshPeers() }
                    }
                    .buttonStyle(.glass)

                    Button("查看后台日志") {
                        service.openLogFile()
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func peerRow(_ peer: EasyTierPeer) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(peer.isLocal ? Color.blue : (peer.isP2P ? Color.green : Color.orange))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.hostname.replacingOccurrences(of: "PublicServer_", with: "协调节点 · "))
                    .font(.body.weight(.medium))
                Text("\(peer.ipv4.isEmpty ? peer.displayCost : peer.ipv4) · \(peer.natType)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(peer.isLocal ? "本机" : "\(peer.latMs) ms")
                    .font(.body.weight(.medium))
                    .monospacedDigit()
                Text(peer.isLocal ? peer.version : "\(peer.displayProto) · \(peer.lossRate)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Helpers

    private var statusColor: Color {
        switch service.phase {
        case .disconnected: .secondary
        case .connecting: .orange
        case .p2pConnected: .green
        case .relayed: .yellow
        }
    }

    private var latencyNumberText: String {
        if let lat = service.windowsPeer?.latencyValue {
            return "\(Int(lat.rounded()))"
        }
        return "—"
    }

    private var latencyColor: Color {
        guard let lat = service.windowsPeer?.latencyValue else { return .secondary }
        if lat < 45 { return .green }
        if lat < 85 { return .orange }
        return .primary
    }

    private var linkModeText: String {
        guard let win = service.windowsPeer else { return "未连接" }
        return win.isP2P ? "P2P 点对点直连 · \(win.displayProto)" : "公共节点中继 · \(win.displayProto)"
    }

    private var trafficText: String {
        guard let win = service.windowsPeer else { return "—" }
        return "\(win.rxBytes) / \(win.txBytes)"
    }
}

private struct LatencySparkline: View {
    let samples: [Double]
    let tint: Color

    var body: some View {
        Canvas { context, size in
            guard samples.count >= 2 else {
                let midY = size.height / 2
                var line = Path()
                line.move(to: CGPoint(x: 0, y: midY))
                line.addLine(to: CGPoint(x: size.width, y: midY))
                context.stroke(line, with: .color(.secondary.opacity(0.25)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                return
            }

            let minVal = max(0, (samples.min() ?? 0) - 4)
            let maxVal = max(minVal + 10, (samples.max() ?? 50) + 4)
            let span = maxVal - minVal

            var line = Path()
            for (idx, val) in samples.enumerated() {
                let x = size.width * CGFloat(idx) / CGFloat(samples.count - 1)
                let y = size.height - CGFloat((val - minVal) / span) * (size.height - 6) - 3
                if idx == 0 {
                    line.move(to: CGPoint(x: x, y: y))
                } else {
                    line.addLine(to: CGPoint(x: x, y: y))
                }
            }

            var fill = line
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()

            context.fill(
                fill,
                with: .linearGradient(
                    Gradient(colors: [tint.opacity(0.25), tint.opacity(0.0)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }
}
