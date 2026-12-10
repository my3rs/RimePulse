import Foundation

/// 每日输入统计（用于首页看板趋势图）
public struct DailyInputMetric: Identifiable, Equatable, Sendable {
    public var id: String { dateString }
    public let dateString: String
    public let date: Date
    public let charCount: Int
    public let wordCount: Int
    public let activeSeconds: Double
    public let peakCPM: Double

    /// 当日平均输入速度（字/分钟）
    public var averageCPM: Double {
        guard activeSeconds >= 1.0, charCount > 0 else { return 0 }
        return Double(charCount) / (activeSeconds / 60.0)
    }

    public init(
        dateString: String,
        date: Date,
        charCount: Int,
        wordCount: Int,
        activeSeconds: Double,
        peakCPM: Double
    ) {
        self.dateString = dateString
        self.date = date
        self.charCount = charCount
        self.wordCount = wordCount
        self.activeSeconds = activeSeconds
        self.peakCPM = peakCPM
    }
}

/// 今日按小时输入统计（用于首页「今日」模式分时段趋势图）
public struct HourlyInputMetric: Identifiable, Equatable, Sendable {
    public var id: Int { hour }
    public let hour: Int
    public let charCount: Int
    public let wordCount: Int
    public let activeSeconds: Double
    public let peakCPM: Double

    /// 该小时平均输入速度（字/分钟）
    public var averageCPM: Double {
        guard activeSeconds >= 1.0, charCount > 0 else { return 0 }
        return Double(charCount) / (activeSeconds / 60.0)
    }

    public init(
        hour: Int,
        charCount: Int,
        wordCount: Int,
        activeSeconds: Double,
        peakCPM: Double
    ) {
        self.hour = hour
        self.charCount = charCount
        self.wordCount = wordCount
        self.activeSeconds = activeSeconds
        self.peakCPM = peakCPM
    }
}

/// 首页看板汇总指标
public struct DashboardSummary: Equatable, Sendable {
    public let totalChars: Int
    public let totalWords: Int
    public let totalActiveSeconds: Double
    public let peakCPM: Double

    /// 区间平均输入速度（字/分钟）
    public var averageCPM: Double {
        guard totalActiveSeconds >= 1.0, totalChars > 0 else { return 0 }
        return Double(totalChars) / (totalActiveSeconds / 60.0)
    }

    public init(
        totalChars: Int = 0,
        totalWords: Int = 0,
        totalActiveSeconds: Double = 0,
        peakCPM: Double = 0
    ) {
        self.totalChars = totalChars
        self.totalWords = totalWords
        self.totalActiveSeconds = totalActiveSeconds
        self.peakCPM = peakCPM
    }
}

/// 全量高频词统计项（不区分中英文）
public struct FrequentWordStat: Identifiable, Equatable, Sendable {
    public var id: String { word }
    public let word: String
    public let count: Int
    public let lastUsed: Date

    public init(word: String, count: Int, lastUsed: Date) {
        self.word = word
        self.count = count
        self.lastUsed = lastUsed
    }
}

/// 多时间跨度输入字数概览（对应菜单栏看板 1天 / 1周 / 1月 / 1年 四列指标）
public struct InputHorizonOverview: Equatable, Sendable {
    public let dayChars: Int
    public let weekChars: Int
    public let monthChars: Int
    public let yearChars: Int

    public init(
        dayChars: Int = 0,
        weekChars: Int = 0,
        monthChars: Int = 0,
        yearChars: Int = 0
    ) {
        self.dayChars = dayChars
        self.weekChars = weekChars
        self.monthChars = monthChars
        self.yearChars = yearChars
    }
}

/// 候选新词处理状态汇总（用于计算新词养护转化率）
public struct CandidateStatusSummary: Equatable, Sendable {
    public let activeCount: Int
    public let addedCount: Int
    public let ignoredCount: Int

    /// 已处理词条数（已加入词库 + 已忽略）
    public var processedCount: Int {
        addedCount + ignoredCount
    }

    /// 候选池总词条数
    public var totalCount: Int {
        activeCount + addedCount + ignoredCount
    }

    /// 处理完成率（0.0 ~ 1.0；无待办积压时为 1.0）
    public var processedRatio: Double {
        guard totalCount > 0 else { return 1.0 }
        return Double(processedCount) / Double(totalCount)
    }

    public init(activeCount: Int = 0, addedCount: Int = 0, ignoredCount: Int = 0) {
        self.activeCount = activeCount
        self.addedCount = addedCount
        self.ignoredCount = ignoredCount
    }
}

/// 紧凑数量格式化工具（如 2620 -> "2.6K"，1947000 -> "1.9M"）
public enum CompactCountFormatter {
    public static func format(_ count: Int) -> String {
        let clamped = max(0, count)
        let value = Double(clamped)
        if value >= 1_000_000_000 {
            return trimTrailingZero(String(format: "%.1f", value / 1_000_000_000)) + "B"
        } else if value >= 1_000_000 {
            return trimTrailingZero(String(format: "%.1f", value / 1_000_000)) + "M"
        } else if value >= 1_000 {
            return trimTrailingZero(String(format: "%.1f", value / 1_000)) + "K"
        } else {
            return "\(clamped)"
        }
    }

    private static func trimTrailingZero(_ text: String) -> String {
        text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}

/// 实时输入速度与有效活跃时长计算器
/// - 连续输入间隔 <= 5 秒累加真实间隔；超过 5 秒视为停顿，仅给当前输入按字数估算基础时长，避免挂机拉低平均速度
/// - 峰值速度使用 10 秒滑动窗口计算（至少覆盖 2 秒且 >= 4 字符才计入峰值，防止单瞬间虚高）
public struct InputSpeedTracker: Sendable {
    private let maxContinuousGap: TimeInterval = 5.0
    private let peakWindowSeconds: TimeInterval = 10.0

    private var lastEventTime: Date?
    private var recentEvents: [(timestamp: Date, chars: Int)] = []

    public init() {}

    /// 记录一次输入事件，返回本次应累加的活跃时长（秒）及当前窗口瞬时速度（CPM）
    public mutating func record(charCount: Int, at timestamp: Date = Date()) -> (activeSeconds: Double, instantCPM: Double) {
        guard charCount > 0 else { return (0, 0) }

        let activeDelta: Double
        if let last = lastEventTime {
            let gap = timestamp.timeIntervalSince(last)
            if gap > 0 && gap <= maxContinuousGap {
                activeDelta = max(0.2, gap)
            } else {
                // 新一段连续打字：按字数估算首词耗时（约 0.25s/字，上限 1.5s）
                activeDelta = min(1.5, max(0.3, Double(charCount) * 0.25))
            }
        } else {
            activeDelta = min(1.5, max(0.3, Double(charCount) * 0.25))
        }
        lastEventTime = timestamp

        // 维护 10 秒滑动窗口计算瞬时峰值速度
        recentEvents.append((timestamp, charCount))
        let cutoff = timestamp.addingTimeInterval(-peakWindowSeconds)
        recentEvents.removeAll { $0.timestamp < cutoff }

        var instantCPM: Double = 0
        if let first = recentEvents.first {
            let span = timestamp.timeIntervalSince(first.timestamp)
            let windowChars = recentEvents.reduce(0) { $0 + $1.chars }
            if span >= 2.0 && windowChars >= 4 {
                instantCPM = Double(windowChars) / (span / 60.0)
            }
        }

        return (activeDelta, instantCPM)
    }
}
