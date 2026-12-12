import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class EasyTierService {
    static let logPath = "/tmp/easytier-mac.log"
    static let moonlightDomain = "com.moonlight-stream.Moonlight"
    static let moonlightAppPath = "/Applications/Moonlight.app"

    private static let defaultsTargetIPKey = "EasyTierLink.targetIP"
    private static let defaultsTargetHostKey = "EasyTierLink.targetHostName"

    var targetIP: String {
        didSet {
            UserDefaults.standard.set(targetIP, forKey: Self.defaultsTargetIPKey)
        }
    }

    var targetHostName: String {
        didSet {
            UserDefaults.standard.set(targetHostName, forKey: Self.defaultsTargetHostKey)
        }
    }

    var peers: [EasyTierPeer] = []
    var latencyHistory: [Double] = []
    var phase: ConnectionPhase = .disconnected
    var isTransitioning = false
    var statusMessage: String?
    var lastUpdated: Date?

    var selectedBitrate: BitratePreset = .wan30
    var selectedMouseMode: MouseMode = .desktop
    var moonlightNeedsRestart = false

    private var pollTask: Task<Void, Never>?

    var cliPath: String {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/easytier")
        let candidates = [
            base.appendingPathComponent("easytier-macos-aarch64/easytier-cli").path,
            base.appendingPathComponent("easytier-macos-x86_64/easytier-cli").path,
            base.appendingPathComponent("easytier-cli").path
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[0]
    }

    var startScriptPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/easytier/start-mac.sh").path
    }

    var moonlightCLIPath: String? {
        ["/opt/homebrew/bin/moonlight", "/usr/local/bin/moonlight"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    var windowsPeer: EasyTierPeer? {
        peers.first(where: { $0.isTarget(ip: targetIP, hostname: targetHostName) })
    }

    var localPeer: EasyTierPeer? {
        peers.first(where: { $0.isLocal })
    }

    var publicPeers: [EasyTierPeer] {
        peers.filter { $0.isPublicServer }
    }

    var devicePeers: [EasyTierPeer] {
        peers.filter { !$0.isPublicServer }
    }

    var menuBarLabel: String {
        switch phase {
        case .disconnected:
            return "ET"
        case .connecting:
            return "…"
        case .p2pConnected, .relayed:
            if let lat = windowsPeer?.latencyValue {
                return "\(Int(lat.rounded()))ms"
            }
            return "ON"
        }
    }

    init() {
        self.targetIP = UserDefaults.standard.string(forKey: Self.defaultsTargetIPKey) ?? "10.144.144.1"
        self.targetHostName = UserDefaults.standard.string(forKey: Self.defaultsTargetHostKey) ?? "win-pc"
        loadMoonlightPrefs()
        startPolling()
    }

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshPeers()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func refreshPeers() async {
        let cli = cliPath
        let result = await Task.detached(priority: .utility) {
            Self.runCommand(executable: cli, arguments: ["-o", "json", "peer"])
        }.value

        guard result.exitCode == 0,
              let data = result.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([EasyTierPeer].self, from: data),
              !decoded.isEmpty else {
            if !isTransitioning {
                peers = []
                phase = .disconnected
            }
            return
        }

        peers = decoded
        lastUpdated = Date()

        if let target = decoded.first(where: { $0.isTarget(ip: targetIP, hostname: targetHostName) }) {
            phase = target.isP2P ? .p2pConnected : .relayed
            if let lat = target.latencyValue {
                latencyHistory.append(lat)
                if latencyHistory.count > 24 {
                    latencyHistory.removeFirst(latencyHistory.count - 24)
                }
            }
        } else {
            phase = .connecting
        }
    }

    func toggleConnection() async {
        if phase == .disconnected {
            await connectEasyTier()
        } else {
            await disconnectEasyTier()
        }
    }

    func connectEasyTier() async {
        let script = startScriptPath
        guard FileManager.default.isExecutableFile(atPath: script) else {
            statusMessage = "未找到启动脚本: \(script)"
            return
        }
        isTransitioning = true
        statusMessage = "正在请求系统授权启动 EasyTier…"
        let cmd = """
        do shell script "/usr/bin/perl -MPOSIX=setsid -e 'fork() && exit 0; setsid(); open STDIN, q{<}, q{/dev/null}; open STDOUT, q{>}, q{\(Self.logPath)}; open STDERR, q{>&STDOUT}; exec @ARGV' \(script)" with administrator privileges
        """
        let res = await Task.detached(priority: .userInitiated) {
            Self.runCommand(executable: "/usr/bin/osascript", arguments: ["-e", cmd])
        }.value

        if res.exitCode == 0 {
            phase = .connecting
            statusMessage = "正在建立 P2P 直连…"
            try? await Task.sleep(for: .seconds(1.5))
            await refreshPeers()
            statusMessage = nil
        } else {
            statusMessage = res.stderr.contains("User canceled") || res.stderr.contains("-128")
                ? "已取消授权"
                : "启动失败: \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        isTransitioning = false
    }

    func disconnectEasyTier() async {
        isTransitioning = true
        statusMessage = "正在断开 EasyTier…"
        let cmd = """
        do shell script "pkill -x easytier-core || true" with administrator privileges
        """
        let res = await Task.detached(priority: .userInitiated) {
            Self.runCommand(executable: "/usr/bin/osascript", arguments: ["-e", cmd])
        }.value

        if res.exitCode == 0 {
            peers = []
            latencyHistory = []
            phase = .disconnected
            statusMessage = nil
        } else {
            statusMessage = res.stderr.contains("User canceled") || res.stderr.contains("-128")
                ? "已取消授权"
                : "停止失败: \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        isTransitioning = false
    }

    func loadMoonlightPrefs() {
        let domain = Self.moonlightDomain
        let brOut = Self.runCommand(executable: "/usr/bin/defaults", arguments: ["read", domain, "bitrate"]).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let br = Int(brOut), let preset = BitratePreset(rawValue: br) {
            selectedBitrate = preset
        }

        let mouseOut = Self.runCommand(executable: "/usr/bin/defaults", arguments: ["read", domain, "mouseacceleration"]).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        selectedMouseMode = (mouseOut == "1" || mouseOut.lowercased() == "true") ? .desktop : .game
    }

    func updateBitrate(_ preset: BitratePreset) {
        selectedBitrate = preset
        applyMoonlightPrefs()
    }

    func updateMouseMode(_ mode: MouseMode) {
        selectedMouseMode = mode
        applyMoonlightPrefs()
    }

    func syncTargetHostToMoonlight() {
        applyMoonlightPrefs()
    }

    private func applyMoonlightPrefs() {
        let domain = Self.moonlightDomain
        if isMoonlightRunning() {
            moonlightNeedsRestart = true
            statusMessage = "已更新偏好，启动或重连 Moonlight 后生效"
        } else {
            writeMoonlightDefaults(domain: domain)
            moonlightNeedsRestart = false
            statusMessage = "已同步至 Moonlight"
        }
    }

    private func writeMoonlightDefaults(domain: String) {
        _ = Self.runCommand(executable: "/usr/bin/defaults", arguments: ["write", domain, "hosts.2.manualaddress", "-string", targetIP])
        _ = Self.runCommand(executable: "/usr/bin/defaults", arguments: ["write", domain, "hosts.2.manualport", "-int", "47989"])
        _ = Self.runCommand(executable: "/usr/bin/defaults", arguments: ["write", domain, "bitrate", "-int", "\(selectedBitrate.rawValue)"])
        _ = Self.runCommand(executable: "/usr/bin/defaults", arguments: ["write", domain, "unlockbitrate", "-bool", "true"])
        _ = Self.runCommand(executable: "/usr/bin/defaults", arguments: ["write", domain, "mouseacceleration", "-bool", selectedMouseMode.isAbsoluteDesktop ? "true" : "false"])
    }

    func launchMoonlight(directDesktop: Bool) async {
        let domain = Self.moonlightDomain
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == domain || $0.localizedName == "Moonlight"
        }
        if !runningApps.isEmpty && moonlightNeedsRestart {
            for app in runningApps {
                app.terminate()
            }
            try? await Task.sleep(for: .milliseconds(900))
        }
        writeMoonlightDefaults(domain: domain)
        moonlightNeedsRestart = false
        statusMessage = directDesktop ? "正在直连 Windows 桌面…" : "已打开 Moonlight"

        if directDesktop, let cli = moonlightCLIPath {
            let ip = targetIP
            Task.detached(priority: .userInitiated) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: cli)
                proc.arguments = ["stream", ip, "Desktop"]
                try? proc.run()
            }
        } else {
            let url = URL(fileURLWithPath: Self.moonlightAppPath)
            let config = NSWorkspace.OpenConfiguration()
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
    }

    func openApolloWebUI() {
        if let url = URL(string: "https://\(targetIP):47990") {
            NSWorkspace.shared.open(url)
        }
    }

    func copyTargetIP() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(targetIP, forType: .string)
        statusMessage = "已复制 \(targetIP)"
    }

    func openLogFile() {
        let url = URL(fileURLWithPath: Self.logPath)
        if FileManager.default.fileExists(atPath: Self.logPath) {
            NSWorkspace.shared.open(url)
        } else {
            statusMessage = "当前无后台日志文件"
        }
    }

    private func isMoonlightRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == Self.moonlightDomain || $0.localizedName == "Moonlight"
        }
    }

    nonisolated private static func runCommand(executable: String, arguments: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
            process.waitUntilExit()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            return (
                process.terminationStatus,
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            return (-1, "", error.localizedDescription)
        }
    }
}
