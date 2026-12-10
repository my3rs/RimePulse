import AppKit
import RimePulseCore
import SwiftUI

/// 清透暗黑玻璃单页菜单栏数据看板主视图
struct MenuBarDashboardPanelView: View {
    let hostBackdropKind: MenuBarWindowGlassConfigurator.HostBackdropKind

    @Environment(DictWorkspaceStore.self) private var store
    @Environment(PulseStore.self) private var pulseStore
    @Environment(AppSettings.self) private var settings
    @Environment(\.openWindow) private var openWindow

    @State private var isRefreshing: Bool = false
    @State private var isMainBtnHovered: Bool = false

    /// 全词库已索引总词条数（合并原词库标签页的核心规模信息）
    private var totalIndexedWords: Int {
        store.dictFiles.reduce(0) { sum, file in
            sum + (store.dictSummary(for: file)?.totalWordCount ?? 0)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            topUtilityHeader

            if !settings.dashboardStatsEnabled {
                statsDisabledBanner
            }

            MenuBarOverviewTabView()

            footerBar
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: MenuBarTheme.panelWidth)
        .menuBarRootGlassSurface(
            hostKind: hostBackdropKind,
            translucency: settings.menuBarTranslucency
        )
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .task {
            await store.ensureLoaded()
            await pulseStore.ensureStarted()
            await pulseStore.reloadMenuBarStats()
        }
    }

    // MARK: - 1. 顶栏快捷操作区

    private var topUtilityHeader: some View {
        HStack(spacing: 8) {
            Button {
                AppDelegate.activateMainApp()
                openWindow(id: "main")
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                    Text("主窗口")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Color.white.opacity(0.92))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .menuBarNavPillStyle(isSelected: false, isHovered: isMainBtnHovered)
            }
            .buttonStyle(.plain)
            .onHover { isMainBtnHovered = $0 }
            .help("打开 RimePulse 主窗口")

            if let notice = pulseStore.statusNotice {
                Text(notice)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.52))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            MenuBarCircleIconButton(
                systemImage: "bolt.fill",
                isSpinning: store.isDeploying,
                helpText: store.isDeploying ? "正在重新部署鼠须管..." : "重新部署鼠须管（⇧⌘R）"
            ) {
                Task { await store.deploySquirrel() }
            }
            .disabled(store.isDeploying)

            MenuBarCircleIconButton(
                systemImage: settings.pulseEnabled ? "pause.fill" : "play.fill",
                isActive: settings.pulseEnabled,
                helpText: settings.pulseEnabled ? "后台新词捕获运行中（点击暂停）" : "后台新词捕获已暂停（点击恢复）"
            ) {
                settings.pulseEnabled.toggle()
                pulseStore.syncWatchersWithSettings()
            }
        }
    }

    private var statsDisabledBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.bar.xaxis")
                .foregroundStyle(MenuBarTheme.neonAmber)
            Text("输入统计当前已关闭，开启后自动记录速度与热力图")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.76))
            Spacer()
            Button("开启") {
                settings.dashboardStatsEnabled = true
                Task {
                    await pulseStore.reloadDashboard()
                    await pulseStore.reloadMenuBarStats()
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(MenuBarTheme.neonGreen)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.28))
        )
    }

    // MARK: - 2. 底栏状态与工具按钮

    private var footerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(settings.pulseEnabled ? MenuBarTheme.neonGreen : Color.white.opacity(0.28))
                    .frame(width: 6, height: 6)

                Text(footerSummaryText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.64))
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 8) {
                MenuBarCircleIconButton(
                    systemImage: "arrow.clockwise",
                    isSpinning: isRefreshing,
                    helpText: "刷新看板统计数据"
                ) {
                    Task {
                        isRefreshing = true
                        await pulseStore.reload()
                        await pulseStore.reloadMenuBarStats()
                        try? await Task.sleep(for: .milliseconds(250))
                        isRefreshing = false
                    }
                }

                MenuBarSettingsCircleButton()

                MenuBarCircleIconButton(
                    systemImage: "power",
                    helpText: "退出 RimePulse（⌘Q）"
                ) {
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(.top, 2)
    }

    private var footerSummaryText: String {
        let dictCount = store.dictFiles.count
        let totalWords = totalIndexedWords
        if totalWords > 0 {
            return "\(dictCount) 个词库 · 共 \(CompactCountFormatter.format(totalWords)) 词"
        }
        return "已加载 \(dictCount) 个词库"
    }
}

/// 底栏圆形偏好设置按钮
private struct MenuBarSettingsCircleButton: View {
    @State private var isHovered: Bool = false

    var body: some View {
        SettingsLink {
            Image(systemName: "gearshape")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(isHovered ? 0.98 : 0.82))
                .frame(width: 26, height: 26)
                .menuBarCircleGlass(isHovered: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .simultaneousGesture(TapGesture().onEnded {
            AppDelegate.activateMainApp()
        })
        .help("打开偏好设置（⌘,）")
    }
}
