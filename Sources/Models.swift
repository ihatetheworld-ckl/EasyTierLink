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
    case stream = "串流调优"
    case nodes = "网络节点"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.67percent"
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
