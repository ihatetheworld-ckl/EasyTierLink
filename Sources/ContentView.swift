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

    // MARK: - 2. Stream Tuning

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
