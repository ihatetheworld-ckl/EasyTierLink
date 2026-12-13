import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class EasyTierService {
    static let logPath = "/tmp/easytier-mac.log"
    static let moonlightDomain = "com.moonlight-stream.Moonlight"
    static let moonlightAppPath = "/Applications/Moonlight.app"
    static let helperPath = "/usr/local/libexec/easytierlink-helper"
    static let supportDir = "/Library/Application Support/EasyTierLink"
    static let sudoersPath = "/etc/sudoers.d/easytierlink"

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
    var isHelperInstalled = false
    var statusMessage: String?
    var lastUpdated: Date?

    var bridgeStatus: BridgeStatusPayload?
    var isRefreshingBridge = false
    var autoConnectEnabled = true
    var autoDisconnectEnabled = true
    var idleDisconnectMinutes = 15

    var selectedBitrate: BitratePreset = .wan30
    var selectedMouseMode: MouseMode = .desktop
    var moonlightNeedsRestart = false

    private var pollTask: Task<Void, Never>?
    private var bridgeSettingsSynced = false

    var cliPath: String {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/easytier")
        let candidates = [
            base.appendingPathComponent("easytier-macos-aarch64/easytier-cli").path,
            base.appendingPathComponent("easytier-macos-x86_64/easytier-cli").path,
            base.appendingPathComponent("easytier-cli").path
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[0]
    }

    var coreBinaryPath: String {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/easytier")
        let candidates = [
            base.appendingPathComponent("easytier-macos-aarch64/easytier-core").path,
            base.appendingPathComponent("easytier-macos-x86_64/easytier-core").path,
            base.appendingPathComponent("easytier-core").path
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[0]
    }

    var bridgeScriptPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var candidates = [
            home.appendingPathComponent(".local/bin/etlink").path,
            "/usr/local/bin/etlink",
        ]
        if let bundleBridge = Bundle.main.resourceURL?.appendingPathComponent("bridge/etlink.py").path {
            candidates.insert(bundleBridge, at: 1)
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0) } ?? candidates[0]
    }

    var startScriptPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/easytier/start-mac.sh").path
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
        Task {
            await refreshHelperStatus()
            await refreshBridgeStatus(includeWindows: true)
        }
        startPolling()
    }

    func refreshHelperStatus() async {
        guard FileManager.default.isExecutableFile(atPath: Self.helperPath) else {
            isHelperInstalled = false
            return
        }
        let helper = Self.helperPath
        let res = await Task.detached(priority: .utility) {
            Self.runCommand(executable: "/usr/bin/sudo", arguments: ["-n", helper, "status"])
        }.value
        isHelperInstalled = (res.exitCode == 0)
    }

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                await self?.refreshPeers()
                await self?.refreshBridgeStatus(includeWindows: false)
                if tick % 15 == 14 {
                    await self?.checkBridgeIdleDisconnect()
                }
                tick &+= 1
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func refreshBridgeStatus(includeWindows: Bool) async {
        let script = bridgeScriptPath
        guard FileManager.default.fileExists(atPath: script) else { return }
        if includeWindows {
            isRefreshingBridge = true
        }
        defer {
            if includeWindows {
                isRefreshingBridge = false
            }
        }
        let args = includeWindows ? [script, "status", "--json"] : [script, "status", "--json", "--local-only"]
        let res = await Task.detached(priority: .utility) {
            Self.runCommand(executable: "/usr/bin/python3", arguments: args)
        }.value
        guard res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(BridgeStatusPayload.self, from: data) else {
            return
        }
        bridgeStatus = decoded
        if !bridgeSettingsSynced {
            autoConnectEnabled = decoded.settings.autoConnectEnabled
            autoDisconnectEnabled = decoded.settings.autoDisconnectEnabled
            idleDisconnectMinutes = decoded.settings.idleDisconnectMinutes
            bridgeSettingsSynced = true
        }
    }

    func updateBridgeSettings(autoConnect: Bool, autoDisconnect: Bool, idleMinutes: Int) async {
        autoConnectEnabled = autoConnect
        autoDisconnectEnabled = autoDisconnect
        idleDisconnectMinutes = idleMinutes
        let script = bridgeScriptPath
        guard FileManager.default.fileExists(atPath: script) else { return }
        let args = [
            script, "config",
            "--auto-connect", autoConnect ? "true" : "false",
            "--auto-disconnect", autoDisconnect ? "true" : "false",
            "--idle-minutes", "\(idleMinutes)"
        ]
        _ = await Task.detached(priority: .utility) {
            Self.runCommand(executable: "/usr/bin/python3", arguments: args)
        }.value
        await refreshBridgeStatus(includeWindows: false)
    }

    func closeAllBridgeTunnels() async {
        let script = bridgeScriptPath
        guard FileManager.default.fileExists(atPath: script) else { return }
        _ = await Task.detached(priority: .userInitiated) {
            Self.runCommand(executable: "/usr/bin/python3", arguments: [script, "tunnel-close-all"])
        }.value
        statusMessage = "已关闭全部端口隧道"
        await refreshBridgeStatus(includeWindows: false)
    }

    private func checkBridgeIdleDisconnect() async {
        guard autoDisconnectEnabled, bridgeStatus?.settings.startedByBridge == true else { return }
        let script = bridgeScriptPath
        guard FileManager.default.fileExists(atPath: script) else { return }
        _ = await Task.detached(priority: .utility) {
            Self.runCommand(executable: "/usr/bin/python3", arguments: [script, "check-idle"])
        }.value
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
        isTransitioning = true
        defer { isTransitioning = false }

        await refreshHelperStatus()
        let res: (exitCode: Int32, stdout: String, stderr: String)
        if isHelperInstalled {
            statusMessage = "正在启动 EasyTier…"
            let helper = Self.helperPath
            res = await Task.detached(priority: .userInitiated) {
                Self.runCommand(executable: "/usr/bin/sudo", arguments: ["-n", helper, "start"])
            }.value
        } else {
            let script = startScriptPath
            guard FileManager.default.isExecutableFile(atPath: script) else {
                statusMessage = "未找到启动脚本: \(script)"
                return
            }
            guard FileManager.default.isExecutableFile(atPath: coreBinaryPath) else {
                statusMessage = "未找到核心程序: \(coreBinaryPath)"
                return
            }
            statusMessage = "首次连接请通过触控 ID 或密码完成一次性授权…"
            res = await installHelperAndRun(action: "start")
        }

        if res.exitCode == 0 {
            let script = bridgeScriptPath
            if FileManager.default.fileExists(atPath: script) {
                _ = await Task.detached(priority: .utility) {
                    Self.runCommand(executable: "/usr/bin/python3", arguments: [script, "mark-manual"])
                }.value
            }
            await refreshHelperStatus()
            phase = .connecting
            statusMessage = "正在建立 P2P 直连…"
            try? await Task.sleep(for: .seconds(1.5))
            await refreshPeers()
            statusMessage = nil
        } else {
            statusMessage = Self.isUserCanceled(res)
                ? "已取消授权"
                : "启动失败: \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }

    func disconnectEasyTier() async {
        isTransitioning = true
        defer { isTransitioning = false }

        await refreshHelperStatus()
        let res: (exitCode: Int32, stdout: String, stderr: String)
        if isHelperInstalled {
            statusMessage = "正在断开 EasyTier…"
            let helper = Self.helperPath
            res = await Task.detached(priority: .userInitiated) {
                Self.runCommand(executable: "/usr/bin/sudo", arguments: ["-n", helper, "stop"])
            }.value
        } else if FileManager.default.isExecutableFile(atPath: startScriptPath),
                  FileManager.default.isExecutableFile(atPath: coreBinaryPath) {
            statusMessage = "首次操作请通过触控 ID 或密码完成一次性授权…"
            res = await installHelperAndRun(action: "stop")
        } else {
            statusMessage = "正在断开 EasyTier…"
            res = await runPrivilegedAppleScript(
                shellCommand: "/usr/bin/pkill -x easytier-core || true",
                prompt: "EasyTierLink 需要授权以停止 EasyTier 进程。"
            )
        }

        if res.exitCode == 0 {
            await refreshHelperStatus()
            peers = []
            latencyHistory = []
            phase = .disconnected
            statusMessage = nil
        } else {
            statusMessage = Self.isUserCanceled(res)
                ? "已取消授权"
                : "停止失败: \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }

    func installPasswordlessHelper() async {
        isTransitioning = true
        defer { isTransitioning = false }

        guard FileManager.default.isExecutableFile(atPath: startScriptPath) else {
            statusMessage = "未找到启动脚本: \(startScriptPath)"
            return
        }
        guard FileManager.default.isExecutableFile(atPath: coreBinaryPath) else {
            statusMessage = "未找到核心程序: \(coreBinaryPath)"
            return
        }

        statusMessage = "请通过触控 ID 或密码完成一次性授权…"
        let res = await installHelperAndRun(action: "status")
        await refreshHelperStatus()
        if res.exitCode == 0 && isHelperInstalled {
            statusMessage = "已启用免密授权，后续连接与断开无需再验证"
        } else {
            statusMessage = Self.isUserCanceled(res)
                ? "已取消授权"
                : "授权失败: \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }

    func uninstallPasswordlessHelper() async {
        isTransitioning = true
        defer { isTransitioning = false }

        statusMessage = "正在移除免密授权…"
        let quotedHelper = Self.shellSingleQuote(Self.helperPath)
        let cmd = """
        if [ -x \(quotedHelper) ]; then
          \(quotedHelper) uninstall
        else
          /bin/rm -f \(Self.shellSingleQuote(Self.sudoersPath)) \(quotedHelper)
          /bin/rm -rf \(Self.shellSingleQuote(Self.supportDir))
        fi
        """
        let res = await runPrivilegedAppleScript(
            shellCommand: cmd,
            prompt: "EasyTierLink 需要授权以移除免密连接组件与 sudoers 规则。"
        )
        await refreshHelperStatus()
        await refreshPeers()
        if res.exitCode == 0 {
            statusMessage = "已移除免密授权"
        } else {
            statusMessage = Self.isUserCanceled(res)
                ? "已取消移除"
                : "移除失败: \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }

    private func installHelperAndRun(action: String) async -> (exitCode: Int32, stdout: String, stderr: String) {
        let validActions = Set(["start", "stop", "status"])
        guard validActions.contains(action) else {
            return (-1, "", "无效的操作: \(action)")
        }
        let userName = NSUserName()
        let userRegex = try? NSRegularExpression(pattern: "^[A-Za-z0-9._-]+$")
        let userRange = NSRange(location: 0, length: userName.utf16.count)
        guard userRegex?.firstMatch(in: userName, range: userRange) != nil else {
            return (-1, "", "用户名格式不支持自动配置: \(userName)")
        }

        let startScript = startScriptPath
        let coreBin = coreBinaryPath
        guard FileManager.default.isExecutableFile(atPath: startScript),
              FileManager.default.isExecutableFile(atPath: coreBin) else {
            return (-1, "", "未找到 EasyTier 启动脚本或核心程序")
        }

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("easytierlink-install-\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let installerScript = """
        #!/bin/zsh
        set -euo pipefail
        umask 022

        USER_NAME=\(Self.shellSingleQuote(userName))
        SRC_SCRIPT=\(Self.shellSingleQuote(startScript))
        SRC_CORE=\(Self.shellSingleQuote(coreBin))
        SUPPORT_DIR=\(Self.shellSingleQuote(Self.supportDir))
        HELPER_PATH=\(Self.shellSingleQuote(Self.helperPath))
        SUDOERS_PATH=\(Self.shellSingleQuote(Self.sudoersPath))
        SUDOERS_TMP="/etc/sudoers.d/.easytierlink.tmp"
        LOG_PATH=\(Self.shellSingleQuote(Self.logPath))
        ACTION=\(Self.shellSingleQuote(action))

        cleanup() {
          /bin/rm -f "$SUDOERS_TMP"
        }
        trap cleanup EXIT

        /bin/mkdir -p "$SUPPORT_DIR" "/usr/local/libexec" "/etc/sudoers.d"
        /usr/sbin/chown root:wheel "$SUPPORT_DIR" "/usr/local/libexec"
        /bin/chmod 755 "$SUPPORT_DIR" "/usr/local/libexec"

        /bin/cp "$SRC_CORE" "$SUPPORT_DIR/easytier-core"
        /usr/sbin/chown root:wheel "$SUPPORT_DIR/easytier-core"
        /bin/chmod 755 "$SUPPORT_DIR/easytier-core"

        OLD="$SRC_CORE" NEW="$SUPPORT_DIR/easytier-core" /usr/bin/perl -pe 's/\\Q$ENV{OLD}\\E/$ENV{NEW}/g' "$SRC_SCRIPT" > "$SUPPORT_DIR/start-mac.sh"
        /usr/sbin/chown root:wheel "$SUPPORT_DIR/start-mac.sh"
        /bin/chmod 700 "$SUPPORT_DIR/start-mac.sh"

        /bin/cat > "$HELPER_PATH" <<'HELPER_EOF'
        #!/bin/zsh
        set -euo pipefail

        SUPPORT_DIR="/Library/Application Support/EasyTierLink"
        CORE_BIN="$SUPPORT_DIR/easytier-core"
        START_SCRIPT="$SUPPORT_DIR/start-mac.sh"
        LOG_PATH="/tmp/easytier-mac.log"
        HELPER_PATH="/usr/local/libexec/easytierlink-helper"
        SUDOERS_PATH="/etc/sudoers.d/easytierlink"

        stop_core() {
          if ! /usr/bin/pgrep -x easytier-core >/dev/null 2>&1; then
            return 0
          fi
          /usr/bin/pkill -INT -x easytier-core || true
          for _ in 1 2 3 4 5 6; do
            /bin/sleep 0.25
            /usr/bin/pgrep -x easytier-core >/dev/null 2>&1 || return 0
          done
          /usr/bin/pkill -TERM -x easytier-core || true
          for _ in 1 2 3 4; do
            /bin/sleep 0.25
            /usr/bin/pgrep -x easytier-core >/dev/null 2>&1 || return 0
          done
          /usr/bin/pkill -KILL -x easytier-core || true
          for _ in 1 2 3 4; do
            /bin/sleep 0.25
            /usr/bin/pgrep -x easytier-core >/dev/null 2>&1 || return 0
          done
        }

        case "${1:-}" in
          start)
            if /usr/bin/pgrep -x easytier-core >/dev/null 2>&1; then
              exit 0
            fi
            /usr/bin/touch "$LOG_PATH"
            /bin/chmod 644 "$LOG_PATH"
            /usr/bin/perl -MPOSIX=setsid -e '
              fork() && exit 0;
              setsid();
              open(STDIN, "<", "/dev/null") or die $!;
              open(STDOUT, ">", $ARGV[0]) or die $!;
              open(STDERR, ">&", \\*STDOUT) or die $!;
              exec { $ARGV[1] } $ARGV[1] or die "exec failed: $!";
            ' "$LOG_PATH" "$START_SCRIPT"
            ;;
          stop)
            stop_core
            ;;
          status)
            [[ -x "$CORE_BIN" && -x "$START_SCRIPT" ]]
            ;;
          uninstall)
            stop_core
            /bin/rm -f "$SUDOERS_PATH" "$HELPER_PATH"
            /bin/rm -rf "$SUPPORT_DIR"
            ;;
          *)
            echo "usage: $0 {start|stop|status|uninstall}" >&2
            exit 2
            ;;
        esac
        HELPER_EOF
        /usr/sbin/chown root:wheel "$HELPER_PATH"
        /bin/chmod 755 "$HELPER_PATH"

        /bin/cat > "$SUDOERS_TMP" <<SUDOERS_EOF
        # EasyTierLink passwordless tunnel helper
        $USER_NAME ALL=(root) NOPASSWD: $HELPER_PATH start, $HELPER_PATH stop, $HELPER_PATH status
        SUDOERS_EOF
        /usr/sbin/chown root:wheel "$SUDOERS_TMP"
        /bin/chmod 440 "$SUDOERS_TMP"
        /usr/sbin/visudo -cf "$SUDOERS_TMP" >/dev/null
        /bin/mv "$SUDOERS_TMP" "$SUDOERS_PATH"

        "$HELPER_PATH" "$ACTION"
        """

        do {
            try installerScript.write(to: tmpURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tmpURL.path)
        } catch {
            return (-1, "", "写入安装脚本失败: \(error.localizedDescription)")
        }

        return await runPrivilegedAppleScript(
            shellCommand: "/bin/zsh \(Self.shellSingleQuote(tmpURL.path))",
            prompt: "EasyTierLink 需要一次性授权以安装免密连接组件，之后连接与断开将不再询问密码。"
        )
    }

    private func runPrivilegedAppleScript(shellCommand: String, prompt: String) async -> (exitCode: Int32, stdout: String, stderr: String) {
        NSApp.activate(ignoringOtherApps: true)
        let escapedCmd = Self.appleScriptEscape(shellCommand)
        let escapedPrompt = Self.appleScriptEscape(prompt)
        let source = "do shell script \"\(escapedCmd)\" with prompt \"\(escapedPrompt)\" with administrator privileges"

        return await Task.detached(priority: .userInitiated) {
            var errorInfo: NSDictionary?
            guard let script = NSAppleScript(source: source) else {
                return (-1, "", "无法创建授权脚本")
            }
            if let result = script.executeAndReturnError(&errorInfo) as NSAppleEventDescriptor? {
                return (0, result.stringValue ?? "", "")
            }
            let code = (errorInfo?[NSAppleScript.errorNumber] as? NSNumber)?.int32Value ?? -1
            let message = (errorInfo?[NSAppleScript.errorMessage] as? String)
                ?? (errorInfo?[NSAppleScript.errorBriefMessage] as? String)
                ?? "授权执行失败"
            return (code, "", message)
        }.value
    }

    private nonisolated static func appleScriptEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private nonisolated static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private nonisolated static func isUserCanceled(_ res: (exitCode: Int32, stdout: String, stderr: String)) -> Bool {
        res.exitCode == -128 || res.stderr.contains("User canceled") || res.stderr.contains("用户已取消")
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
        if !runningApps.isEmpty && (directDesktop || moonlightNeedsRestart) {
            for app in runningApps {
                app.terminate()
            }
            try? await Task.sleep(for: .milliseconds(700))
        }
        writeMoonlightDefaults(domain: domain)
        moonlightNeedsRestart = false
        statusMessage = directDesktop ? "正在直连 Windows 桌面…" : "已打开 Moonlight"

        let url = URL(fileURLWithPath: Self.moonlightAppPath)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if directDesktop {
            config.arguments = [
                "stream",
                "--bitrate", "\(selectedBitrate.rawValue)",
                selectedMouseMode.isAbsoluteDesktop ? "--absolute-mouse" : "--no-absolute-mouse",
                targetIP,
                "Desktop"
            ]
        }
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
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
