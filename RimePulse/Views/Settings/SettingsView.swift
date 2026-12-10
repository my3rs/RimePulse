import AppKit
import RimePulseCore
import ServiceManagement
import SwiftUI

/// 应用偏好设置页（`⌘,`）
struct SettingsView: View {
    private enum SettingsTab: Hashable {
        case general
        case pulse
        case ai
    }

    @Environment(AppSettings.self) private var settings
    @Environment(DictWorkspaceStore.self) private var store
    @Environment(PulseStore.self) private var pulseStore
    @State private var selectedTab: SettingsTab = .general

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsTab()
                .environment(settings)
                .environment(store)
                .tabItem {
                    Label("通用", systemImage: "gearshape")
                }
                .tag(SettingsTab.general)

            PulseSettingsTab()
                .environment(settings)
                .environment(store)
                .environment(pulseStore)
                .tabItem {
                    Label("新词捕获", systemImage: "sparkles")
                }
                .tag(SettingsTab.pulse)

            AISettingsTab()
                .environment(settings)
                .tabItem {
                    Label("AI 助手", systemImage: "wand.and.stars")
                }
                .tag(SettingsTab.ai)
        }
        .frame(width: 540, height: 470)
    }
}

// MARK: - 通用设置

private struct GeneralSettingsTab: View {
    @Environment(AppSettings.self) private var settings
    @Environment(DictWorkspaceStore.self) private var store

    @State private var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?

    var body: some View {
        @Bindable var bindableSettings = settings

        Form {
            Section("Rime 词库路径") {
                HStack {
                    Text(settings.rimeDirectoryPath)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("选择...") {
                        pickRimeDirectory()
                    }
                    Button("恢复默认") {
                        settings.rimeDirectoryPath = RimeDirectory.defaultDirectoryURL.path
                        Task { await store.refreshDirectory() }
                    }
                }

                Picker("五笔单字参考码表", selection: $bindableSettings.referenceDictFileName) {
                    if store.dictFiles.isEmpty {
                        Text(settings.referenceDictFileName)
                            .tag(settings.referenceDictFileName)
                    } else {
                        ForEach(store.dictFiles) { file in
                            Text("\(file.displayName)（\(file.fileName)）")
                                .tag(file.fileName)
                        }
                    }
                }
                .onChange(of: settings.referenceDictFileName) { _, _ in
                    Task { await store.refreshDirectory() }
                }
            }

            Section("编辑与部署") {
                Toggle("保存词库后自动重新部署", isOn: $bindableSettings.autoDeployOnSave)

                Picker("英文词自动编码策略", selection: $bindableSettings.englishPrefixLength) {
                    Text("全小写").tag(0)
                    Text("前 4 码").tag(4)
                    Text("前 6 码").tag(6)
                }
            }

            Section("菜单栏面板") {
                Toggle("启用菜单栏数据看板面板", isOn: $bindableSettings.menuBarPanelEnabled)

                if settings.menuBarPanelEnabled {
                    HStack(spacing: 10) {
                        Text("背景通透度")
                        Spacer()
                        Text("深邃")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(value: $bindableSettings.menuBarTranslucency, in: 0.20...0.85)
                            .frame(width: 170)
                        Text("极透")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(Int(round(settings.menuBarTranslucency * 100)))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }

                    Stepper(
                        "每日输入字数目标：\(settings.dailyCharGoal.formatted()) 字",
                        value: $bindableSettings.dailyCharGoal,
                        in: 500...30_000,
                        step: 500
                    )
                }

                Text("开启后点击菜单栏图标展示多标签可视化看板；关闭后退回经典极简快捷菜单。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("系统") {
                Toggle("登录时自动启动", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        updateLaunchAtLogin(enabled: newValue)
                    }

                if let launchError {
                    Text(launchError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func pickRimeDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.rimeDirectoryURL
        panel.prompt = "选择 Rime 目录"

        if panel.runModal() == .OK, let selectedURL = panel.url {
            settings.rimeDirectoryPath = selectedURL.path
            Task { await store.refreshDirectory() }
        }
    }

    private func updateLaunchAtLogin(enabled: Bool) {
        launchError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchError = "设置开机自启失败：\(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

// MARK: - 新词捕获设置

private struct PulseSettingsTab: View {
    @Environment(AppSettings.self) private var settings
    @Environment(DictWorkspaceStore.self) private var store
    @Environment(PulseStore.self) private var pulseStore

    @State private var selectedSchemaID: String = ""
    @State private var newBlacklistID: String = ""
    @State private var isConfirmingClearStats: Bool = false

    var body: some View {
        @Bindable var bindableSettings = settings

        Form {
            Section("首页输入统计") {
                Toggle("启用首页输入统计", isOn: $bindableSettings.dashboardStatsEnabled)
                    .onChange(of: settings.dashboardStatsEnabled) { _, enabled in
                        if !enabled && store.activeDestination == .dashboard {
                            store.activeDestination = .dict
                        } else if enabled {
                            Task { await pulseStore.reloadDashboard() }
                        }
                    }

                HStack {
                    Text("记录输入速度、字数与高频词归属；关闭后将停止记录并隐藏左侧「首页」导航。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清空统计数据", role: .destructive) {
                        isConfirmingClearStats = true
                    }
                    .controlSize(.small)
                }
            }

            Section("捕获开关与阈值") {
                Toggle("启用后台高频新词捕获", isOn: $bindableSettings.pulseEnabled)
                    .onChange(of: settings.pulseEnabled) { _, _ in
                        pulseStore.syncWatchersWithSettings()
                    }

                Stepper(
                    "入榜最小出现次数：\(settings.candidateThreshold) 次",
                    value: $bindableSettings.candidateThreshold,
                    in: 2...20
                )
                .onChange(of: settings.candidateThreshold) { _, _ in
                    Task { await pulseStore.reload() }
                }

                Picker("中文新词默认目标词库", selection: $bindableSettings.targetUserDictFileName) {
                    ForEach(store.dictFiles) { file in
                        Text(file.displayName).tag(file.fileName)
                    }
                }

                Picker("英文新词默认目标词库", selection: $bindableSettings.targetEnglishDictFileName) {
                    ForEach(store.dictFiles) { file in
                        Text(file.displayName).tag(file.fileName)
                    }
                }
            }

            Section("中文新词通道（Rime 上屏监听）") {
                Toggle("启用中文新词捕获", isOn: $bindableSettings.chineseCaptureEnabled)
                    .onChange(of: settings.chineseCaptureEnabled) { _, _ in
                        pulseStore.syncWatchersWithSettings()
                    }

                if pulseStore.availableSchemas.isEmpty {
                    Text("未在当前 Rime 目录中发现输入方案")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        Picker("目标方案", selection: $selectedSchemaID) {
                            ForEach(pulseStore.availableSchemas) { schema in
                                Text(
                                    schema.isLuaLoggerInstalled
                                        ? "\(schema.displayName)（已安装）"
                                        : schema.displayName
                                )
                                .tag(schema.schemaID)
                            }
                        }

                        if let current = pulseStore.availableSchemas.first(where: { $0.schemaID == selectedSchemaID }) {
                            if current.isLuaLoggerInstalled {
                                Button("卸载", role: .destructive) {
                                    Task { await pulseStore.uninstallLuaLogger(for: current.schemaID) }
                                }
                                .disabled(pulseStore.isUpdatingLuaInstall)
                            } else {
                                Button("一键安装") {
                                    Task { await pulseStore.installLuaLogger(for: current.schemaID) }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(pulseStore.isUpdatingLuaInstall)
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        Image(systemName: pulseStore.hasInstalledChineseLogger ? "checkmark.circle.fill" : "info.circle")
                            .foregroundStyle(pulseStore.hasInstalledChineseLogger ? .green : .secondary)
                        Text(
                            pulseStore.luaInstallNotice
                                ?? (pulseStore.hasInstalledChineseLogger
                                    ? "监听脚本已就绪，鼠须管上屏中文时自动记录"
                                    : "点击「一键安装」自动挂载监听脚本并重新部署鼠须管")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            Section("英文新词通道（键盘字母流）") {
                Toggle("启用英文新词捕获", isOn: $bindableSettings.englishCaptureEnabled)
                    .onChange(of: settings.englishCaptureEnabled) { _, _ in
                        pulseStore.syncWatchersWithSettings()
                    }

                HStack {
                    Label(
                        pulseStore.hasInputMonitoringPermission ? "输入监控权限已授权" : "尚未授予输入监控权限",
                        systemImage: pulseStore.hasInputMonitoringPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(pulseStore.hasInputMonitoringPermission ? .green : .orange)
                    .font(.callout)
                    Spacer()
                    if !pulseStore.hasInputMonitoringPermission {
                        Button("前往授权") {
                            EnglishWordTap.requestPermissionAndOpenSettings()
                        }
                        Button("定位应用") {
                            EnglishWordTap.revealAppInFinder()
                        }
                        .help("若系统设置列表未自动显示，可定位 RimePulse.app 后直接拖入")
                    }
                    Button("刷新") {
                        pulseStore.refreshPermissionStatus()
                    }
                }
            }

            Section("英文通道屏蔽应用（Bundle ID）") {
                HStack(spacing: 8) {
                    TextField("如：com.apple.Terminal", text: $newBlacklistID)
                        .textFieldStyle(.roundedBorder)
                    Button("添加") {
                        let trimmed = newBlacklistID.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, !settings.blacklistedBundleIDs.contains(trimmed) else { return }
                        settings.blacklistedBundleIDs.append(trimmed)
                        newBlacklistID = ""
                        pulseStore.syncWatchersWithSettings()
                    }
                    .disabled(newBlacklistID.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                ForEach(settings.blacklistedBundleIDs, id: \.self) { bundleID in
                    HStack {
                        Text(bundleID)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("移除", role: .destructive) {
                            settings.blacklistedBundleIDs.removeAll { $0 == bundleID }
                            pulseStore.syncWatchersWithSettings()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "确认清空首页输入统计数据？",
            isPresented: $isConfirmingClearStats,
            titleVisibility: .visible
        ) {
            Button("清空统计数据", role: .destructive) {
                Task { await pulseStore.clearDashboardStats() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅清空输入速度、字数与高频词统计，不会影响「新词发现」候选词与 Rime 词库文件。")
        }
        .onAppear {
            pulseStore.refreshPermissionStatus()
            pulseStore.refreshSchemas()
            if selectedSchemaID.isEmpty, let first = pulseStore.availableSchemas.first {
                selectedSchemaID = first.schemaID
            }
        }
    }
}

// MARK: - AI 助手设置

private struct AISettingsTab: View {
    @Environment(AppSettings.self) private var settings

    @State private var isTesting: Bool = false
    @State private var testResultMessage: String?
    @State private var testSucceeded: Bool = false

    var body: some View {
        @Bindable var bindableSettings = settings

        Form {
            Section("接口配置") {
                TextField("Base URL", text: $bindableSettings.aiBaseURL, prompt: Text("https://api.example.com/v1"))
                    .font(.system(.body, design: .monospaced))

                SecureField("API Key", text: $bindableSettings.aiAPIKey, prompt: Text("本地模型可留空"))
                    .font(.system(.body, design: .monospaced))

                TextField("模型名称", text: $bindableSettings.aiModel, prompt: Text("输入模型名称"))
                    .font(.system(.body, design: .monospaced))
            }

            Section {
                HStack {
                    Button {
                        runConnectionTest()
                    } label: {
                        if isTesting {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("测试中...")
                            }
                        } else {
                            Text("测试连接")
                        }
                    }
                    .disabled(isTesting || !settings.aiConfig.isConfigured)

                    Spacer()

                    if let message = testResultMessage {
                        Label(
                            message,
                            systemImage: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(testSucceeded ? .green : .red)
                        .lineLimit(2)
                    }
                }
            } footer: {
                Text("API Key 保存在系统钥匙串中；仅在点击 AI 功能时发送候选词列表。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func runConnectionTest() {
        isTesting = true
        testResultMessage = nil
        let config = settings.aiConfig

        Task {
            do {
                _ = try await AIClient.testConnection(config: config)
                testSucceeded = true
                testResultMessage = "连接成功"
            } catch {
                testSucceeded = false
                testResultMessage = error.localizedDescription
            }
            isTesting = false
        }
    }
}
