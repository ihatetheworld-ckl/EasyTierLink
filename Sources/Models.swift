import Foundation

struct EasyTierPeer: Codable, Identifiable, Equatable, Sendable {
    let cidr: String
    let ipv4: String
    let hostname: String
    let cost: String
    let latMs: String
    let lossRate: String
    let rxBytes: String
    let txBytes: String
    let tunnelProto: String
    let natType: String
    let id: String
    let version: String

    enum CodingKeys: String, CodingKey {
        case cidr, ipv4, hostname, cost
        case latMs = "lat_ms"
        case lossRate = "loss_rate"
        case rxBytes = "rx_bytes"
        case txBytes = "tx_bytes"
        case tunnelProto = "tunnel_proto"
        case natType = "nat_type"
        case id, version
    }

    var isLocal: Bool { cost.lowercased() == "local" }
    var isPublicServer: Bool { hostname.hasPrefix("PublicServer") || ipv4.isEmpty }
    var isP2P: Bool { cost.lowercased() == "p2p" }

    func isTarget(ip: String, hostname targetHostname: String) -> Bool {
        ipv4 == ip || (!targetHostname.isEmpty && hostname == targetHostname)
    }

    var latencyValue: Double? {
        Double(latMs.trimmingCharacters(in: .whitespaces))
    }

    var displayCost: String {
        if isLocal { return "本机" }
        if isP2P { return "P2P 直连" }
        return "中继 (\(cost))"
    }

    var displayProto: String {
        let p = tunnelProto.trimmingCharacters(in: .whitespaces)
        return (p.isEmpty || p == "-") ? "—" : p.uppercased()
    }
}

enum SidebarTab: String, CaseIterable, Identifiable {
    case overview = "概览"
    case bridge = "算力桥接"
    case stream = "串流调优"
    case nodes = "网络节点"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.67percent"
        case .bridge: "cpu"
        case .stream: "gamecontroller"
        case .nodes: "network"
        }
    }
}

enum ConnectionPhase: Equatable {
    case disconnected
    case connecting
    case p2pConnected
    case relayed

    var label: String {
        switch self {
        case .disconnected: "未连接"
        case .connecting: "连接中"
        case .p2pConnected: "P2P 直连"
        case .relayed: "中继连接"
        }
    }
}

enum BitratePreset: Int, CaseIterable, Identifiable {
    case wan30 = 30000
    case balanced60 = 60000
    case lan120 = 120000

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .wan30: "30M 外网"
        case .balanced60: "60M 流畅"
        case .lan120: "120M 局域网"
        }
    }

    var shortLabel: String {
        switch self {
        case .wan30: "30M"
        case .balanced60: "60M"
        case .lan120: "120M"
        }
    }
}

enum MouseMode: Int, CaseIterable, Identifiable {
    case game = 0
    case desktop = 1

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .game: "游戏锁鼠"
        case .desktop: "桌面自由"
        }
    }

    var isAbsoluteDesktop: Bool {
        self == .desktop
    }
}

struct BridgeRouteInfo: Codable, Equatable, Sendable {
    let route: String
    let host: String?
    let port: Int
    let rttMs: Double?
    let autoStarted: Bool?

    enum CodingKeys: String, CodingKey {
        case route, host, port
        case rttMs = "rtt_ms"
        case autoStarted = "auto_started"
    }
}

struct MacMetrics: Codable, Equatable, Sendable {
    let totalGb: Double
    let usedGb: Double
    let freeGb: Double
    let freePercent: Int
    let swapUsedMb: Double
    let pressureLevel: String
    let shouldOffloadMedium: Bool

    enum CodingKeys: String, CodingKey {
        case totalGb = "total_gb"
        case usedGb = "used_gb"
        case freeGb = "free_gb"
        case freePercent = "free_percent"
        case swapUsedMb = "swap_used_mb"
        case pressureLevel = "pressure_level"
        case shouldOffloadMedium = "should_offload_medium"
    }
}

struct WindowsMetrics: Codable, Equatable, Sendable {
    let cpuName: String
    let cpuLoadPercent: Int?
    let cores: Int
    let threads: Int
    let ramTotalGb: Double
    let ramUsedGb: Double
    let ramFreeGb: Double
    let wslDistro: String
    let wslRunning: Bool
    let capturedEpoch: Int

    enum CodingKeys: String, CodingKey {
        case cpuName = "cpu_name"
        case cpuLoadPercent = "cpu_load_percent"
        case cores, threads
        case ramTotalGb = "ram_total_gb"
        case ramUsedGb = "ram_used_gb"
        case ramFreeGb = "ram_free_gb"
        case wslDistro = "wsl_distro"
        case wslRunning = "wsl_running"
        case capturedEpoch = "captured_epoch"
    }
}

struct BridgeIntegrations: Codable, Equatable, Sendable {
    let sshKeyReady: Bool
    let helperInstalled: Bool
    let codexMcpRegistered: Bool
    let antigravityMcpRegistered: Bool

    enum CodingKeys: String, CodingKey {
        case sshKeyReady = "ssh_key_ready"
        case helperInstalled = "helper_installed"
        case codexMcpRegistered = "codex_mcp_registered"
        case antigravityMcpRegistered = "antigravity_mcp_registered"
    }
}

struct BridgeSettingsInfo: Codable, Equatable, Sendable {
    let defaultTarget: String
    let autoConnectEnabled: Bool
    let autoDisconnectEnabled: Bool
    let idleDisconnectMinutes: Int
    let startedByBridge: Bool
    let lastActivityEpoch: Double

    enum CodingKeys: String, CodingKey {
        case defaultTarget = "default_target"
        case autoConnectEnabled = "auto_connect_enabled"
        case autoDisconnectEnabled = "auto_disconnect_enabled"
        case idleDisconnectMinutes = "idle_disconnect_minutes"
        case startedByBridge = "started_by_bridge"
        case lastActivityEpoch = "last_activity_epoch"
    }
}

struct BridgeJobRecord: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let project: String
    let target: String
    let command: String
    let route: String
    let status: String
    let exitCode: Int?
    let elapsedMs: Double?

    enum CodingKeys: String, CodingKey {
        case id, project, target, command, route, status
        case exitCode = "exit_code"
        case elapsedMs = "elapsed_ms"
    }
}

struct BridgeTunnelRecord: Codable, Identifiable, Equatable, Sendable {
    let pid: Int
    let localPort: Int
    let remotePort: Int
    let host: String
    let route: String

    var id: String { "\(pid)-\(localPort)-\(remotePort)" }

    enum CodingKeys: String, CodingKey {
        case pid, host, route
        case localPort = "local_port"
        case remotePort = "remote_port"
    }
}

struct BridgeStatusPayload: Codable, Equatable, Sendable {
    let route: BridgeRouteInfo
    let mac: MacMetrics
    let windows: WindowsMetrics?
    let windowsLive: Bool
    let windowsError: String?
    let easytierRunning: Bool
    let integrations: BridgeIntegrations
    let settings: BridgeSettingsInfo
    let activeJobs: [BridgeJobRecord]
    let recentJobs: [BridgeJobRecord]
    let activeTunnels: [BridgeTunnelRecord]

    enum CodingKeys: String, CodingKey {
        case route, mac, windows
        case windowsLive = "windows_live"
        case windowsError = "windows_error"
        case easytierRunning = "easytier_running"
        case integrations, settings
        case activeJobs = "active_jobs"
        case recentJobs = "recent_jobs"
        case activeTunnels = "active_tunnels"
    }
}
