import Foundation

/// 候选新词类型
public enum CandidateWordKind: String, CaseIterable, Codable, Sendable {
    /// 中文词组（来自 Rime 上屏 N-gram 聚合）
    case chinese
    /// 英文词（来自键盘字母流缓冲）
    case english

    public var displayName: String {
        switch self {
        case .chinese: return "中文"
        case .english: return "英文"
        }
    }
}

/// 候选新词处理状态
public enum CandidateWordStatus: String, Codable, Sendable {
    /// 待处理（展示在候选榜）
    case active
    /// 用户已忽略（不再提示）
    case ignored
    /// 已一键加入词库
    case added
}

/// 高频未收录候选新词模型
public struct CandidateWord: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { word }
    public let word: String
    public let kind: CandidateWordKind
    public let count: Int
    public let firstSeen: Date
    public let lastSeen: Date
    public let status: CandidateWordStatus

    public init(
        word: String,
        kind: CandidateWordKind,
        count: Int,
        firstSeen: Date,
        lastSeen: Date,
        status: CandidateWordStatus = .active
    ) {
        self.word = word
        self.kind = kind
        self.count = count
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.status = status
    }
}

/// 每日捕获统计（供 Swift Charts 展示近 N 天趋势）
public struct DailyCaptureStat: Identifiable, Equatable, Sendable {
    public var id: String { dateString }
    public let dateString: String
    public let date: Date
    public let chineseCount: Int
    public let englishCount: Int

    public var totalCount: Int {
        chineseCount + englishCount
    }

    public init(dateString: String, date: Date, chineseCount: Int, englishCount: Int) {
        self.dateString = dateString
        self.date = date
        self.chineseCount = chineseCount
        self.englishCount = englishCount
    }
}
