import AppKit
import SwiftUI

@main
struct EasyTierLinkApp: App {
    @State private var service = EasyTierService()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("EasyTierLink", id: "main") {
            ContentView(service: service)
        }
        .defaultSize(width: 660, height: 430)
        .windowToolbarStyle(.unified)

        MenuBarExtra {
            Text(menuStatusText)
                .font(.caption)
            Divider()
            Button("打开 EasyTierLink 主面板") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("直连 Windows 桌面 (Moonlight)") {
                Task { await service.launchMoonlight(directDesktop: true) }
            }
            Button("打开 Moonlight") {
                Task { await service.launchMoonlight(directDesktop: false) }
            }
            Button("打开 Apollo 管理台") {
                service.openApolloWebUI()
            }
            Divider()
            Button(service.phase == .disconnected ? "连接 EasyTier" : "断开 EasyTier") {
                Task { await service.toggleConnection() }
            }
            Divider()
            Button("退出 EasyTierLink") {
                NSApplication.shared.terminate(nil)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: menuBarSymbol)
                Text(service.menuBarLabel)
                    .monospacedDigit()
            }
        }
    }

    private var menuStatusText: String {
        if let win = service.windowsPeer {
            return "\(win.hostname) (\(win.ipv4)) · \(win.displayCost) · \(win.latMs) ms"
        }
        return "EasyTier: \(service.phase.label)"
    }

    private var menuBarSymbol: String {
        switch service.phase {
        case .disconnected: "bolt.slash"
        case .connecting: "bolt.horizontal"
        case .p2pConnected: "bolt.fill"
        case .relayed: "arrow.triangle.2.circlepath"
        }
    }
}
