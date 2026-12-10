import Foundation
import Observation
import RimePulseCore

/// 应用级偏好设置（基于 UserDefaults 持久化）
@MainActor
@Observable
final class AppSettings {
    private enum Keys {
        static let rimeDirectoryPath = "rimeDirectoryPath"
        static let referenceDictFileName = "referenceDictFileName"
        static let autoDeployOnSave = "autoDeployOnSave"
        static let englishPrefixLength = "englishPrefixLength"
        static let customDisplayNames = "customDisplayNames"
        static let pulseEnabled = "pulseEnabled"
        static let dashboardStatsEnabled = "dashboardStatsEnabled"
        static let menuBarPanelEnabled = "menuBarPanelEnabled"
        static let menuBarTranslucency = "menuBarTranslucency"
        static let dailyCharGoal = "dailyCharGoal"
        static let chineseCaptureEnabled = "chineseCaptureEnabled"
        static let englishCaptureEnabled = "englishCaptureEnabled"
        static let candidateThreshold = "candidateThreshold"
        static let targetUserDictFileName = "targetUserDictFileName"
        static let targetEnglishDictFileName = "targetEnglishDictFileName"
        static let blacklistedBundleIDs = "blacklistedBundleIDs"
        static let aiBaseURL = "aiBaseURL"
        static let aiModel = "aiModel"
        static let aiAPIKeyAccount = "ai_api_key"
    }

    /// Rime 配置目录路径（默认 `~/Library/Rime`）
    var rimeDirectoryPath: String {
        didSet { UserDefaults.standard.set(rimeDirectoryPath, forKey: Keys.rimeDirectoryPath) }
    }

    /// 五笔单字参考码表文件名（默认极点五笔主表）
    var referenceDictFileName: String {
        didSet { UserDefaults.standard.set(referenceDictFileName, forKey: Keys.referenceDictFileName) }
    }

    /// 保存词库后是否自动触发 `Squirrel --reload`
    var autoDeployOnSave: Bool {
        didSet { UserDefaults.standard.set(autoDeployOnSave, forKey: Keys.autoDeployOnSave) }
    }

    /// 英文词编码截断长度（0 表示全小写不截断）
    var englishPrefixLength: Int {
        didSet { UserDefaults.standard.set(englishPrefixLength, forKey: Keys.englishPrefixLength) }
    }

    /// 用户自定义的词库文件名别名映射（文件名 -> 显示名称）
    var customDisplayNames: [String: String] {
        didSet { UserDefaults.standard.set(customDisplayNames, forKey: Keys.customDisplayNames) }
    }

    // MARK: - 阶段 3：高频新词捕获设置

    /// 新词捕获总开关
    var pulseEnabled: Bool {
        didSet { UserDefaults.standard.set(pulseEnabled, forKey: Keys.pulseEnabled) }
    }

    /// 首页输入统计功能开关（关闭后停止记录速度/全量词频，并隐藏左侧「首页」导航）
    var dashboardStatsEnabled: Bool {
        didSet { UserDefaults.standard.set(dashboardStatsEnabled, forKey: Keys.dashboardStatsEnabled) }
    }

    /// 菜单栏数据看板面板开关（开启后展示深色曜石多标签看板，关闭后退回极简快捷菜单）
    var menuBarPanelEnabled: Bool {
        didSet { UserDefaults.standard.set(menuBarPanelEnabled, forKey: Keys.menuBarPanelEnabled) }
    }

    /// 菜单栏面板背景通透度（0.20 深邃熏黑 ~ 0.85 极透琉璃，默认 0.62 高透光）
    var menuBarTranslucency: Double {
        didSet { UserDefaults.standard.set(menuBarTranslucency, forKey: Keys.menuBarTranslucency) }
    }

    /// 每日输入字数目标（用于菜单栏看板「今日目标」圆环进度计算，默认 3000 字）
    var dailyCharGoal: Int {
        didSet { UserDefaults.standard.set(dailyCharGoal, forKey: Keys.dailyCharGoal) }
    }

    /// 通道 1：中文上屏日志监听开关
    var chineseCaptureEnabled: Bool {
        didSet { UserDefaults.standard.set(chineseCaptureEnabled, forKey: Keys.chineseCaptureEnabled) }
    }

    /// 通道 2：英文键盘流监听开关
    var englishCaptureEnabled: Bool {
        didSet { UserDefaults.standard.set(englishCaptureEnabled, forKey: Keys.englishCaptureEnabled) }
    }

    /// 候选新词入榜最小出现次数（默认 3 次）
    var candidateThreshold: Int {
        didSet { UserDefaults.standard.set(candidateThreshold, forKey: Keys.candidateThreshold) }
    }

    /// 一键添加中文新词时的默认目标词库文件名
    var targetUserDictFileName: String {
        didSet { UserDefaults.standard.set(targetUserDictFileName, forKey: Keys.targetUserDictFileName) }
    }

    /// 一键添加英文新词时的默认目标词库文件名
    var targetEnglishDictFileName: String {
        didSet { UserDefaults.standard.set(targetEnglishDictFileName, forKey: Keys.targetEnglishDictFileName) }
    }

    /// 通道 2 屏蔽的应用 Bundle ID 黑名单
    var blacklistedBundleIDs: [String] {
        didSet { UserDefaults.standard.set(blacklistedBundleIDs, forKey: Keys.blacklistedBundleIDs) }
    }

    // MARK: - AI 助手配置（OpenAI 兼容协议）

    /// AI 接口 Base URL（如 `https://api.deepseek.com/v1` 或 `http://localhost:11434/v1`）
    var aiBaseURL: String {
        didSet { UserDefaults.standard.set(aiBaseURL, forKey: Keys.aiBaseURL) }
    }

    /// AI 模型名称（如 `deepseek-chat`、`gpt-4o-mini`、`qwen2.5:7b`）
    var aiModel: String {
        didSet { UserDefaults.standard.set(aiModel, forKey: Keys.aiModel) }
    }

    /// AI API Key（安全存储于 macOS Keychain）
    var aiAPIKey: String {
        didSet { KeychainHelper.save(aiAPIKey, account: Keys.aiAPIKeyAccount) }
    }

    var aiConfig: AIConfig {
        AIConfig(baseURL: aiBaseURL, apiKey: aiAPIKey, model: aiModel)
    }

    var rimeDirectoryURL: URL {
        URL(fileURLWithPath: (rimeDirectoryPath as NSString).expandingTildeInPath, isDirectory: true)
    }

    var englishCodeStrategy: EnglishCodeStrategy {
        englishPrefixLength > 0 ? .prefix(englishPrefixLength) : .fullLowercase
    }

    init() {
        let defaults = UserDefaults.standard
        self.rimeDirectoryPath = defaults.string(forKey: Keys.rimeDirectoryPath)
            ?? RimeDirectory.defaultDirectoryURL.path
        self.referenceDictFileName = defaults.string(forKey: Keys.referenceDictFileName)
            ?? "wubi86_jidian.dict.yaml"
        if defaults.object(forKey: Keys.autoDeployOnSave) == nil {
            self.autoDeployOnSave = true
        } else {
            self.autoDeployOnSave = defaults.bool(forKey: Keys.autoDeployOnSave)
        }
        self.englishPrefixLength = defaults.integer(forKey: Keys.englishPrefixLength)
        self.customDisplayNames = defaults.dictionary(forKey: Keys.customDisplayNames) as? [String: String] ?? [:]

        self.pulseEnabled = defaults.object(forKey: Keys.pulseEnabled) as? Bool ?? true
        self.dashboardStatsEnabled = defaults.object(forKey: Keys.dashboardStatsEnabled) as? Bool ?? true
        self.menuBarPanelEnabled = defaults.object(forKey: Keys.menuBarPanelEnabled) as? Bool ?? true
        if let savedTranslucency = defaults.object(forKey: Keys.menuBarTranslucency) as? Double {
            self.menuBarTranslucency = min(0.88, max(0.15, savedTranslucency))
        } else {
            self.menuBarTranslucency = 0.62
        }
        let savedGoal = defaults.integer(forKey: Keys.dailyCharGoal)
        self.dailyCharGoal = savedGoal >= 500 ? savedGoal : 3_000
        self.chineseCaptureEnabled = defaults.object(forKey: Keys.chineseCaptureEnabled) as? Bool ?? true
        self.englishCaptureEnabled = defaults.object(forKey: Keys.englishCaptureEnabled) as? Bool ?? true
        let savedThreshold = defaults.integer(forKey: Keys.candidateThreshold)
        self.candidateThreshold = savedThreshold > 0 ? savedThreshold : 3
        self.targetUserDictFileName = defaults.string(forKey: Keys.targetUserDictFileName)
            ?? "wubi86_jidian_user.dict.yaml"
        self.targetEnglishDictFileName = defaults.string(forKey: Keys.targetEnglishDictFileName)
            ?? "wubi86_jidian_english.dict.yaml"
        self.blacklistedBundleIDs = defaults.stringArray(forKey: Keys.blacklistedBundleIDs)
            ?? EnglishWordTap.defaultBlacklistedBundleIDs

        self.aiBaseURL = defaults.string(forKey: Keys.aiBaseURL) ?? ""
        self.aiModel = defaults.string(forKey: Keys.aiModel) ?? ""
        self.aiAPIKey = KeychainHelper.load(account: Keys.aiAPIKeyAccount)
    }
}
