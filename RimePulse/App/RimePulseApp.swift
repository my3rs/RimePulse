import SwiftUI

/// RimePulse macOS 应用入口：主窗口 + 菜单栏常驻 + 偏好设置
@main
struct RimePulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @State private var settings: AppSettings
    @State private var workspaceStore: DictWorkspaceStore
    @State private var pulseStore: PulseStore

    init() {
        let appSettings = AppSettings()
        let workspace = DictWorkspaceStore(settings: appSettings)
        let pulse = PulseStore(settings: appSettings, workspaceStore: workspace)
        _settings = State(initialValue: appSettings)
        _workspaceStore = State(initialValue: workspace)
        _pulseStore = State(initialValue: pulse)
    }

    var body: some Scene {
        // 单实例主窗口：关闭后不退出并自动隐藏 Dock 图标，可从菜单栏随时唤起
        Window("RimePulse", id: "main") {
            MainSplitView()
                .environment(settings)
                .environment(workspaceStore)
                .environment(pulseStore)
                .frame(minWidth: 920, minHeight: 540)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("添加词条") {
                    workspaceStore.activeDestination = .dict
                    workspaceStore.isShowingAddPopover = true
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(workspaceStore.currentDict == nil)
            }

            CommandGroup(replacing: .saveItem) {
                Button("保存词库") {
                    Task { await workspaceStore.saveCurrentDict() }
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(workspaceStore.currentDict == nil || !workspaceStore.hasUnsavedChanges)

                Button("立即部署鼠须管") {
                    Task { await workspaceStore.deploySquirrel() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(workspaceStore.isDeploying)
            }
        }

        // 菜单栏常驻图标（使用单色模板图标，自动适配浅色/深色菜单栏）
        MenuBarExtra("RimePulse", image: "MenuBarIcon") {
            MenuBarContentView()
                .environment(settings)
                .environment(workspaceStore)
                .environment(pulseStore)
        }
        .menuBarExtraStyle(.window)

        // 偏好设置窗口（⌘,）
        Settings {
            SettingsView()
                .environment(settings)
                .environment(workspaceStore)
                .environment(pulseStore)
        }
    }
}
