import Foundation
import Observation
import RimePulseCore

/// 首页看板统计时间范围
enum DashboardTimeRange: String, CaseIterable, Identifiable {
    case today = "今日"
    case week = "近 7 天"
    case all = "全部"

    var id: String { rawValue }

    /// 传入 FrequencyStore 的天数参数（nil 表示全部历史）
    var queryDays: Int? {
        switch self {
        case .today: return 1
        case .week: return 7
        case .all: return nil
        }
    }

    /// 趋势图展示天数
    var trendDays: Int {
        switch self {
        case .today, .week: return 7
        case .all: return 14
        }
    }
}

/// 菜单栏看板「高频词词库占比」时间范围切换项（对标 1D / 1W / 1M / 1Y）
enum MenuBarShareRange: String, CaseIterable, Identifiable {
    case day = "1D"
    case week = "1W"
    case month = "1M"
    case year = "1Y"

    var id: String { rawValue }

    var queryDays: Int {
        switch self {
        case .day: return 1
        case .week: return 7
        case .month: return 30
        case .year: return 365
        }
    }
}

/// 高频未收录新词状态容器：协调双通道监听、SQLite 持久化、全词库过滤、首页看板统计与一键加词闭环
@MainActor
@Observable
final class PulseStore {
    /// 达到阈值的待处理候选新词列表
    private(set) var candidates: [CandidateWord] = []
    /// 近 7 天每日捕获统计（供新词发现趋势图使用）
    private(set) var dailyStats: [DailyCaptureStat] = []
    /// 已忽略词条列表（可在设置页恢复）
    private(set) var ignoredWords: [CandidateWord] = []

    /// 首页看板统计数据
    var dashboardRange: DashboardTimeRange = .week {
        didSet {
            guard dashboardRange != oldValue else { return }
            Task { await reloadDashboard() }
        }
    }
    private(set) var dashboardSummary: DashboardSummary = DashboardSummary()
    private(set) var dailyInputMetrics: [DailyInputMetric] = []
    private(set) var todayHourlyMetrics: [HourlyInputMetric] = []
    private(set) var topFrequentWords: [FrequentWordStat] = []

    /// 菜单栏数据看板聚合状态
    var menuBarShareRange: MenuBarShareRange = .month {
        didSet {
            guard menuBarShareRange != oldValue else { return }
            Task { await reloadMenuBarShareWords() }
        }
    }
    private(set) var menuBarHorizon: InputHorizonOverview = InputHorizonOverview()
    private(set) var menuBarTodaySummary: DashboardSummary = DashboardSummary()
    private(set) var menuBarWeekSummary: DashboardSummary = DashboardSummary()
    private(set) var menuBarCandidateSummary: CandidateStatusSummary = CandidateStatusSummary()
    /// 近 32 周（224 天）按日输入序列（驱动热力图与近 30 天活跃率）
    private(set) var menuBarHeatmapMetrics: [DailyInputMetric] = []
    /// 近 7 天高频词（用于计算菜单栏总命中率及中/英文双环命中率）
    private(set) var menuBarWeekTopWords: [FrequentWordStat] = []
    /// 菜单栏占比条对应时间范围的高频词列表
    private(set) var menuBarShareTopWords: [FrequentWordStat] = []

    /// 通道运行状态与权限状态
    private(set) var isEnglishTapRunning: Bool = false
    private(set) var hasInputMonitoringPermission: Bool = false
    /// Rime 方案列表及通道 1 Lua 监听脚本安装状态
    private(set) var availableSchemas: [RimeSchemaInfo] = []
    private(set) var isUpdatingLuaInstall: Bool = false
    private(set) var isReviewingWithAI: Bool = false
    /// AI 为候选词推荐的目标分组映射（word -> groupName）
    private(set) var aiSuggestedGroups: [String: String] = [:]
    var luaInstallNotice: String?
    var statusNotice: String?

    /// 是否至少已有一个方案安装了中文上屏监听脚本
    var hasInstalledChineseLogger: Bool {
        availableSchemas.contains(where: \.isLuaLoggerInstalled)
    }

    private let settings: AppSettings
    private let workspaceStore: DictWorkspaceStore
    private var frequencyStore: FrequencyStore?
    private var rimeWatcher: RimeStreamWatcher?
    private var englishTap: EnglishWordTap?
    /// 跨通道短时去重表（防止 Rime 上屏英文时通道 1 与通道 2 在 3 秒内重复计数）
    private var recentEnglishCommits: [String: Date] = [:]
    /// 看板英文输入统计去重表（与候选词去重解耦，防止已收录英文词被双通道重复计入速度与词频）
    private var recentEnglishUsage: [String: Date] = [:]
    /// 实时输入速度与活跃时长追踪器
    private var speedTracker = InputSpeedTracker()
    /// 首页看板防抖刷新任务（避免高频打字时每次上屏重复查询 SQLite）
    private var dashboardReloadTask: Task<Void, Never>?
    private var hasStarted: Bool = false

    init(settings: AppSettings, workspaceStore: DictWorkspaceStore) {
        self.settings = settings
        self.workspaceStore = workspaceStore
        self.hasInputMonitoringPermission = EnglishWordTap.hasPermission()
        self.frequencyStore = try? FrequencyStore(path: FrequencyStore.defaultDatabaseURL.path)
    }

    // MARK: - 生命周期与监听控制

    /// 幂等启动引擎（支持主窗口与菜单栏任一入口按需触发初始化）
    func ensureStarted() async {
        guard !hasStarted else { return }
        hasStarted = true
        await start()
    }

    /// 启动引擎：加载历史候选数据、按需从历史日志回填看板、扫描 Rime 方案并启动双通道
    func start() async {
        hasStarted = true
        refreshSchemas()
        if settings.dashboardStatsEnabled {
            await backfillDashboardFromCommitLogIfNeeded()
        }
        await pruneAndReload()
        syncWatchersWithSettings()
    }

    /// 扫描当前 Rime 目录下的所有输入方案及其 Lua 监听安装状态
    func refreshSchemas() {
        availableSchemas = RimeLuaInstaller.scanSchemas(in: settings.rimeDirectoryURL)
    }

    /// 一键安装通道 1 Lua 脚本到指定输入方案并自动触发鼠须管部署
    func installLuaLogger(for schemaID: String) async {
        guard !isUpdatingLuaInstall else { return }
        isUpdatingLuaInstall = true
        luaInstallNotice = nil

        let rimeDir = settings.rimeDirectoryURL
        let logPath = RimeStreamWatcher.defaultLogURL.path

        do {
            try await Task.detached(priority: .userInitiated) {
                try RimeLuaInstaller.install(
                    schemaID: schemaID,
                    in: rimeDir,
                    logFilePath: logPath
                )
            }.value

            refreshSchemas()
            syncWatchersWithSettings()
            await workspaceStore.deploySquirrel()
            luaInstallNotice = "已安装到「\(schemaID)」并完成部署"
        } catch {
            luaInstallNotice = "安装失败：\(error.localizedDescription)"
        }

        isUpdatingLuaInstall = false
    }

    /// 一键从指定输入方案无损卸载通道 1 Lua 脚本并自动触发鼠须管部署
    func uninstallLuaLogger(for schemaID: String) async {
        guard !isUpdatingLuaInstall else { return }
        isUpdatingLuaInstall = true
        luaInstallNotice = nil

        let rimeDir = settings.rimeDirectoryURL

        do {
            try await Task.detached(priority: .userInitiated) {
                try RimeLuaInstaller.uninstall(schemaID: schemaID, in: rimeDir)
            }.value

            refreshSchemas()
            await workspaceStore.deploySquirrel()
            luaInstallNotice = "已从「\(schemaID)」卸载并完成部署"
        } catch {
            luaInstallNotice = "卸载失败：\(error.localizedDescription)"
        }

        isUpdatingLuaInstall = false
    }

    /// 按当前偏好设置同步启停中英文双通道监听
    func syncWatchersWithSettings() {
        hasInputMonitoringPermission = EnglishWordTap.hasPermission()

        guard settings.pulseEnabled else {
            stopAllWatchers()
            return
        }

        // 通道 1：Rime 上屏日志监听（同时支持中文词与 Rime 回车上屏的英文词）
        if settings.chineseCaptureEnabled {
            if rimeWatcher == nil {
                let watcher = RimeStreamWatcher(
                    onWordsCaptured: { [weak self] items in
                        Task { @MainActor [weak self] in
                            await self?.ingestCapturedItems(items)
                        }
                    },
                    onCommitsObserved: { [weak self] commits in
                        Task { @MainActor [weak self] in
                            await self?.recordRimeCommits(commits)
                        }
                    }
                )
                watcher.start()
                rimeWatcher = watcher
            }
        } else {
            rimeWatcher?.stop()
            rimeWatcher = nil
        }

        // 通道 2：英文键盘流监听
        if settings.englishCaptureEnabled {
            if englishTap == nil {
                let tap = EnglishWordTap(blacklistedBundleIDs: settings.blacklistedBundleIDs) { [weak self] word in
                    Task { @MainActor [weak self] in
                        await self?.recordEnglishUsage(word: word, at: Date())
                        await self?.ingestCapturedItems([(word, .english)])
                    }
                }
                englishTap = tap
            } else {
                englishTap?.updateBlacklist(settings.blacklistedBundleIDs)
            }
            isEnglishTapRunning = englishTap?.start() ?? false
        } else {
            englishTap?.stop()
            englishTap = nil
            isEnglishTapRunning = false
        }
    }

    func stopAllWatchers() {
        rimeWatcher?.stop()
        rimeWatcher = nil
        englishTap?.stop()
        englishTap = nil
        isEnglishTapRunning = false
    }

    func refreshPermissionStatus() {
        hasInputMonitoringPermission = EnglishWordTap.hasPermission()
        syncWatchersWithSettings()
    }

    // MARK: - 数据加载与入库过滤

    func reload() async {
        guard let frequencyStore else { return }
        let threshold = settings.candidateThreshold

        do {
            let active = try await frequencyStore.fetchActiveCandidates(minCount: threshold)
            let stats = try await frequencyStore.fetchDailyStats(days: 7)
            let ignored = try await frequencyStore.fetchIgnoredWords()

            // 二次过滤：排除已收录进全词库的词条
            candidates = active.filter { !workspaceStore.isWordAlreadyIndexed($0.word) }
            dailyStats = stats
            ignoredWords = ignored
            await reloadDashboard()
            if settings.menuBarPanelEnabled {
                await reloadMenuBarStats()
            }
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    /// 刷新菜单栏多标签数据看板的全部聚合统计
    func reloadMenuBarStats() async {
        guard let frequencyStore else { return }
        let threshold = settings.candidateThreshold
        let shareDays = menuBarShareRange.queryDays

        do {
            async let candidateStatus = frequencyStore.fetchCandidateStatusSummary(minCount: threshold)
            menuBarCandidateSummary = try await candidateStatus

            guard settings.dashboardStatsEnabled else {
                menuBarHorizon = InputHorizonOverview()
                menuBarTodaySummary = DashboardSummary()
                menuBarWeekSummary = DashboardSummary()
                menuBarHeatmapMetrics = []
                menuBarWeekTopWords = []
                menuBarShareTopWords = []
                return
            }

            async let horizon = frequencyStore.fetchInputHorizonOverview()
            async let todaySummary = frequencyStore.fetchDashboardSummary(days: 1)
            async let weekSummary = frequencyStore.fetchDashboardSummary(days: 7)
            async let heatmap = frequencyStore.fetchDailyInputMetrics(days: 224)
            async let weekWords = frequencyStore.fetchTopFrequentWords(days: 7, limit: 120)
            async let shareWords = frequencyStore.fetchTopFrequentWords(days: shareDays, limit: 120)

            menuBarHorizon = try await horizon
            menuBarTodaySummary = try await todaySummary
            menuBarWeekSummary = try await weekSummary
            menuBarHeatmapMetrics = try await heatmap
            menuBarWeekTopWords = try await weekWords
            menuBarShareTopWords = try await shareWords
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    /// 单独刷新菜单栏占比色块条（切换 1D / 1W / 1M / 1Y 时快速响应）
    func reloadMenuBarShareWords() async {
        guard settings.dashboardStatsEnabled, let frequencyStore else {
            menuBarShareTopWords = []
            return
        }
        let shareDays = menuBarShareRange.queryDays
        do {
            menuBarShareTopWords = try await frequencyStore.fetchTopFrequentWords(days: shareDays, limit: 120)
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    /// 刷新首页看板数据（按当前选择的时间范围）
    func reloadDashboard() async {
        guard settings.dashboardStatsEnabled, let frequencyStore else {
            dashboardSummary = DashboardSummary()
            dailyInputMetrics = []
            todayHourlyMetrics = []
            topFrequentWords = []
            return
        }
        let range = dashboardRange
        do {
            async let summary = frequencyStore.fetchDashboardSummary(days: range.queryDays)
            async let metrics = frequencyStore.fetchDailyInputMetrics(days: range.trendDays)
            async let hourly = frequencyStore.fetchTodayHourlyMetrics()
            async let topWords = frequencyStore.fetchTopFrequentWords(days: range.queryDays, limit: 60)

            dashboardSummary = try await summary
            dailyInputMetrics = try await metrics
            todayHourlyMetrics = try await hourly
            topFrequentWords = try await topWords
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    /// 清空首页统计数据（保留新词发现候选列表）
    func clearDashboardStats() async {
        guard let frequencyStore else { return }
        dashboardReloadTask?.cancel()
        do {
            try await frequencyStore.clearDashboardStats()
            dashboardSummary = DashboardSummary()
            dailyInputMetrics = []
            todayHourlyMetrics = []
            topFrequentWords = []
            menuBarHorizon = InputHorizonOverview()
            menuBarTodaySummary = DashboardSummary()
            menuBarWeekSummary = DashboardSummary()
            menuBarHeatmapMetrics = []
            menuBarWeekTopWords = []
            menuBarShareTopWords = []
            statusNotice = "已清空首页输入统计数据"
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    /// 防抖调度看板刷新（合并 1.5 秒内的连续输入，降低后台打字时的查询与 UI 刷新开销）
    private func scheduleDashboardReload() {
        dashboardReloadTask?.cancel()
        dashboardReloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await self?.reloadDashboard()
            if self?.settings.menuBarPanelEnabled == true {
                await self?.reloadMenuBarStats()
            }
        }
    }

    /// 首次升级看板时，若统计表为空但本地已有 Rime 上屏日志，则按真实时间戳自动回填一次历史统计
    private func backfillDashboardFromCommitLogIfNeeded() async {
        guard let frequencyStore else { return }
        let existingSummary = (try? await frequencyStore.fetchDashboardSummary(days: nil)) ?? DashboardSummary()
        guard existingSummary.totalChars == 0 else { return }

        let logURL = RimeStreamWatcher.defaultLogURL
        if FileManager.default.fileExists(atPath: logURL.path),
           let content = try? String(contentsOf: logURL, encoding: .utf8),
           !content.isEmpty {
            let lines = content.split(whereSeparator: \.isNewline)
            var historicalTracker = InputSpeedTracker()
            // 按日期分桶聚合后再批量写入，避免逐行事务开销
            var dayBuckets: [String: (date: Date, chars: Int, words: Int, active: Double, peak: Double, usageWords: [String])] = [:]
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"

            for line in lines {
                let parts = line.split(separator: "\t", maxSplits: 1)
                guard parts.count == 2, let ts = Double(parts[0]) else { continue }
                let timestamp = Date(timeIntervalSince1970: ts)
                let trimmed = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }

                let visibleChars = trimmed.filter { !$0.isWhitespace }.count
                guard visibleChars > 0 else { continue }

                let speed = historicalTracker.record(charCount: visibleChars, at: timestamp)
                let dayKey = formatter.string(from: timestamp)
                var bucket = dayBuckets[dayKey] ?? (timestamp, 0, 0, 0, 0, [])
                bucket.date = timestamp
                bucket.chars += visibleChars
                bucket.words += 1
                bucket.active += speed.activeSeconds
                bucket.peak = max(bucket.peak, speed.instantCPM)

                let englishWords = EnglishWordBuffer.extractEnglishWords(from: trimmed)
                if !englishWords.isEmpty {
                    bucket.usageWords.append(contentsOf: englishWords)
                } else if trimmed.count >= 2 && trimmed.count <= 12 && !trimmed.contains(where: { $0.isPunctuation || $0.isWhitespace }) {
                    bucket.usageWords.append(trimmed)
                }
                dayBuckets[dayKey] = bucket
            }

            for bucket in dayBuckets.values {
                try? await frequencyStore.recordInputActivity(
                    words: bucket.usageWords,
                    charCount: bucket.chars,
                    wordCount: bucket.words,
                    activeSeconds: bucket.active,
                    peakCPM: bucket.peak,
                    at: bucket.date
                )
            }
        }
    }

    /// 记录通道 1（Rime 上屏）的真实输入量、速度与全量词频
    private func recordRimeCommits(_ commits: [(text: String, timestamp: Date)]) async {
        guard settings.dashboardStatsEnabled, let frequencyStore, !commits.isEmpty else { return }
        let now = Date()
        recentEnglishUsage = recentEnglishUsage.filter { now.timeIntervalSince($0.value) < 5.0 }

        var totalChars = 0
        var totalWords = 0
        var totalActive: Double = 0
        var maxPeak: Double = 0
        var usageWords: [String] = []

        for commit in commits {
            let trimmed = commit.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // 统计有效字符数（忽略空白字符）
            let visibleChars = trimmed.filter { !$0.isWhitespace }.count
            guard visibleChars > 0 else { continue }

            let speed = speedTracker.record(charCount: visibleChars, at: commit.timestamp)
            totalChars += visibleChars
            totalWords += 1
            totalActive += speed.activeSeconds
            maxPeak = max(maxPeak, speed.instantCPM)

            // 提取高频词（不区分中英文：英文词提取合法单词，中文整词长度 >= 2 且不含标点直接记录）
            let englishWords = EnglishWordBuffer.extractEnglishWords(from: trimmed)
            if !englishWords.isEmpty {
                for w in englishWords {
                    recentEnglishUsage[w.lowercased()] = now
                    usageWords.append(w)
                }
            } else if trimmed.count >= 2 && trimmed.count <= 12 && !trimmed.contains(where: { $0.isPunctuation || $0.isWhitespace }) {
                usageWords.append(trimmed)
            }
        }

        guard totalChars > 0 else { return }
        do {
            try await frequencyStore.recordInputActivity(
                words: usageWords,
                charCount: totalChars,
                wordCount: totalWords,
                activeSeconds: totalActive,
                peakCPM: maxPeak,
                at: commits.last?.timestamp ?? now
            )
            scheduleDashboardReload()
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    /// 记录通道 2（系统英文键盘）的真实输入量、速度与词频
    private func recordEnglishUsage(word: String, at timestamp: Date) async {
        guard settings.dashboardStatsEnabled, let frequencyStore else { return }
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        recentEnglishUsage = recentEnglishUsage.filter { timestamp.timeIntervalSince($0.value) < 5.0 }
        let key = trimmed.lowercased()
        if let last = recentEnglishUsage[key], timestamp.timeIntervalSince(last) < 3.0 {
            return
        }
        recentEnglishUsage[key] = timestamp

        let speed = speedTracker.record(charCount: trimmed.count, at: timestamp)
        do {
            try await frequencyStore.recordInputActivity(
                words: [trimmed],
                charCount: trimmed.count,
                wordCount: 1,
                activeSeconds: speed.activeSeconds,
                peakCPM: speed.instantCPM,
                at: timestamp
            )
            scheduleDashboardReload()
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    private func pruneAndReload() async {
        if let frequencyStore {
            _ = try? await frequencyStore.pruneStaleLowFrequency(olderThanDays: 14, maxCount: 1)
        }
        await reload()
    }

    private func ingestCapturedItems(_ items: [(word: String, kind: CandidateWordKind)]) async {
        guard let frequencyStore, !items.isEmpty else { return }

        let now = Date()
        // 清理超过 5 秒的旧去重记录
        recentEnglishCommits = recentEnglishCommits.filter { now.timeIntervalSince($0.value) < 5.0 }

        // 过滤掉全词库中已收录的词条，并对英文词执行 3 秒跨通道去重
        let unknownItems: [(word: String, kind: CandidateWordKind)] = items.compactMap { item in
            let trimmed = item.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !workspaceStore.isWordAlreadyIndexed(trimmed) else {
                return nil
            }
            if item.kind == .english {
                let key = trimmed.lowercased()
                if let last = recentEnglishCommits[key], now.timeIntervalSince(last) < 3.0 {
                    return nil
                }
                recentEnglishCommits[key] = now
            }
            return (trimmed, item.kind)
        }
        guard !unknownItems.isEmpty else { return }

        do {
            try await frequencyStore.recordBatch(unknownItems)
            await reload()
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    // MARK: - 一键加词 / 忽略 / 恢复

    /// 获取某候选词的默认目标词库文件
    func defaultTargetDict(for candidate: CandidateWord) -> DictFileInfo? {
        let preferredFileName = candidate.kind == .english
            ? settings.targetEnglishDictFileName
            : settings.targetUserDictFileName
        return workspaceStore.dictFiles.first(where: { $0.fileName == preferredFileName })
            ?? workspaceStore.dictFiles.first
    }

    /// 异步读取指定词库的分组名称列表（普通模式返回空数组）
    func loadGroupNames(for file: DictFileInfo) async -> [String] {
        if workspaceStore.selectedFile?.id == file.id, let current = workspaceStore.currentDict {
            if case .grouped(let groups) = current.body {
                return groups.map(\.name)
            }
            return []
        }

        return await Task.detached(priority: .userInitiated) {
            guard let dict = try? RimeDictParser.load(from: file.url),
                  case .grouped(let groups) = dict.body else {
                return []
            }
            return groups.map(\.name)
        }.value
    }

    /// 菜单栏快捷一键加词（使用默认目标词库及 AI 推荐分组）
    func quickAddCandidate(_ candidate: CandidateWord, customCode: String? = nil) async {
        guard let targetFile = defaultTargetDict(for: candidate) else {
            statusNotice = "未找到可写入的目标词库"
            return
        }
        let code = (customCode ?? workspaceStore.suggestCode(for: candidate.word))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else {
            statusNotice = "无法为「\(candidate.word)」自动生成编码，请在主窗口手动添加"
            return
        }
        await addCandidate(
            candidate,
            code: code,
            priority: "",
            note: "",
            to: targetFile,
            groupName: aiSuggestedGroups[candidate.word]
        )
    }

    /// 将候选新词写入指定词库与分组（原子保存、同步刷新视图并触发热部署）
    func addCandidate(
        _ candidate: CandidateWord,
        code: String,
        priority: String,
        note: String,
        to targetFile: DictFileInfo,
        groupName: String?
    ) async {
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else { return }

        let trimmedPriority = priority.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = groupName?.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            try await Task.detached(priority: .userInitiated) {
                var dict = try RimeDictParser.load(from: targetFile.url)
                let entry = WordEntry(
                    word: candidate.word,
                    code: trimmedCode,
                    priority: trimmedPriority,
                    note: trimmedNote
                )
                dict.insertSorted(entry, intoGroupName: trimmedGroup)
                try RimeDictParser.save(dict)
            }.value

            try await frequencyStore?.markStatus(word: candidate.word, status: .added)
            aiSuggestedGroups.removeValue(forKey: candidate.word)

            if workspaceStore.selectedFile?.id == targetFile.id {
                await workspaceStore.selectFile(targetFile)
            }
            workspaceStore.rebuildDictIndex()
            await reload()

            let groupSuffix = (trimmedGroup?.isEmpty == false) ? " · \(trimmedGroup!)" : ""
            statusNotice = "已将「\(candidate.word)」(\(trimmedCode)) 加入「\(targetFile.displayName)\(groupSuffix)」"

            if settings.autoDeployOnSave {
                await workspaceStore.deploySquirrel()
            }
        } catch {
            statusNotice = "加入词库失败：\(error.localizedDescription)"
        }
    }

    /// 忽略某候选词（不再出现在候选榜）
    func ignoreCandidate(_ candidate: CandidateWord) async {
        do {
            try await frequencyStore?.markStatus(word: candidate.word, status: .ignored)
            await reload()
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    /// 批量忽略多个候选词（用于 AI 去噪确认后一键清理）
    func ignoreWords(_ words: Set<String>) async {
        guard !words.isEmpty else { return }
        do {
            for word in words {
                try await frequencyStore?.markStatus(word: word, status: .ignored)
            }
            await reload()
            statusNotice = "已忽略 \(words.count) 条噪音词"
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    /// 调用 AI 对当前候选列表进行筛选去噪（每次最多审核前 60 条，控制响应速度）
    func reviewCandidatesWithAI() async throws -> [AICandidateReview] {
        let config = settings.aiConfig
        guard config.isConfigured else {
            throw AIClientError.invalidConfiguration("请先在「偏好设置 → AI 助手」中填写 Base URL 与模型名称")
        }
        let targetCandidates = Array(candidates.prefix(60))
        let targetWords = targetCandidates.map(\.word)
        guard !targetWords.isEmpty else { return [] }

        // 用本地全词库索引反查英文候选词是否命中了中文五笔编码（如 wftc -> 什么），零幻觉辅助 AI 判断
        var codeHints: [String: [String]] = [:]
        for item in targetCandidates where item.kind == .english {
            let lowered = item.word.lowercased()
            let chineseMatches = workspaceStore.codeMatches(for: lowered)
                .map(\.word)
                .filter { !WubiEncoder.isPureEnglishWord($0) }
            if !chineseMatches.isEmpty {
                var unique: [String] = []
                for w in chineseMatches where !unique.contains(w) {
                    unique.append(w)
                    if unique.count == 3 { break }
                }
                codeHints[item.word] = unique
            }
        }

        // 读取默认中文目标词库的现有分组列表，让 AI 顺带给出分组建议
        var availableGroups: [String] = []
        if let defaultChineseFile = workspaceStore.dictFiles.first(where: { $0.fileName == settings.targetUserDictFileName }) {
            availableGroups = await loadGroupNames(for: defaultChineseFile)
        }

        isReviewingWithAI = true
        defer { isReviewingWithAI = false }

        let reviews = try await AIClient.reviewCandidates(
            targetWords,
            codeHints: codeHints,
            availableGroups: availableGroups,
            config: config
        )

        // 缓存 AI 推荐的分组，打开加入词库确认面板时自动预选
        for review in reviews where review.keep {
            if let group = review.suggestedGroup?.trimmingCharacters(in: .whitespacesAndNewlines),
               !group.isEmpty {
                aiSuggestedGroups[review.word] = group
            }
        }

        return reviews
    }

    /// 将已忽略词条恢复为待处理状态
    func restoreIgnoredWord(_ word: CandidateWord) async {
        do {
            try await frequencyStore?.markStatus(word: word.word, status: .active)
            await reload()
        } catch {
            statusNotice = error.localizedDescription
        }
    }
}
