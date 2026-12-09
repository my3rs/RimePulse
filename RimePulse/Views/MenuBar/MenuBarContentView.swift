import AppKit
import SwiftUI

/// 菜单栏常驻弹窗：保持极简，仅提供状态概览与核心快捷操作
struct MenuBarContentView: View {
    @Environment(DictWorkspaceStore.self) private var store
    @Environment(PulseStore.self) private var pulseStore
    @Environment(AppSettings.self) private var settings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 顶部状态概览
            HStack(spacing: 8) {
                Image(systemName: "keyboard")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("RimePulse")
                        .font(.headline)
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Circle()
                    .fill(settings.pulseEnabled ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
                    .help(settings.pulseEnabled ? "新词捕获运行中" : "新词捕获已暂停")
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 2)

            Divider()

            // 快捷操作列表
            VStack(spacing: 2) {
                MenuBarRowButton("打开主窗口", systemImage: "macwindow") {
                    AppDelegate.activateMainApp()
                    openWindow(id: "main")
                }

                MenuBarRowButton(
                    settings.pulseEnabled ? "暂停新词捕获" : "恢复新词捕获",
                    systemImage: settings.pulseEnabled ? "pause.circle" : "play.circle"
                ) {
                    settings.pulseEnabled.toggle()
                    pulseStore.syncWatchersWithSettings()
                }

                MenuBarRowButton(
                    store.isDeploying ? "正在部署..." : "重新部署鼠须管",
                    systemImage: "bolt.circle",
                    shortcut: "⇧⌘R"
                ) {
                    Task { await store.deploySquirrel() }
                }
                .disabled(store.isDeploying)

                MenuBarSettingsRow()

                Divider()
                    .padding(.vertical, 4)

                MenuBarRowButton("退出 RimePulse", systemImage: "power", shortcut: "⌘Q") {
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(8)
        .frame(width: 240)
    }

    private var statusSubtitle: String {
        if let notice = pulseStore.statusNotice {
            return notice
        }
        if let status = store.statusMessage {
            return status
        }
        return settings.pulseEnabled ? "新词捕获运行中" : "已暂停捕获"
    }
}

/// 菜单项内容样式：Hover 时采用 macOS 原生系统强调色背景 + 白色前景
private struct MenuBarRowLabel: View {
    let title: String
    let systemImage: String
    let shortcut: String?
    let isHovered: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .frame(width: 16)
                .foregroundStyle(isHovered ? Color.white : Color.primary)
            Text(title)
                .foregroundStyle(isHovered ? Color.white : Color.primary)
            Spacer()
            if let shortcut {
                Text(shortcut)
                    .font(.caption)
                    .foregroundStyle(isHovered ? Color.white.opacity(0.85) : Color.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            isHovered ? Color.accentColor : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
    }
}

/// 带原生系统强调色 Hover 高亮的菜单栏按钮行
private struct MenuBarRowButton: View {
    let title: String
    let systemImage: String
    let shortcut: String?
    let action: () -> Void

    @State private var isHovered: Bool = false

    init(
        _ title: String,
        systemImage: String,
        shortcut: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.shortcut = shortcut
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            MenuBarRowLabel(
                title: title,
                systemImage: systemImage,
                shortcut: shortcut,
                isHovered: isHovered
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// 带原生系统强调色 Hover 高亮的偏好设置链接行
private struct MenuBarSettingsRow: View {
    @State private var isHovered: Bool = false

    var body: some View {
        SettingsLink {
            MenuBarRowLabel(
                title: "偏好设置...",
                systemImage: "gearshape",
                shortcut: "⌘,",
                isHovered: isHovered
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .simultaneousGesture(TapGesture().onEnded {
            AppDelegate.activateMainApp()
        })
    }
}
