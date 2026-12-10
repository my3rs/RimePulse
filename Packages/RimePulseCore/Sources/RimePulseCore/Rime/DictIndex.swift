import Foundation

/// 跨词库同码检索命中结果
public struct CodeMatch: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let word: String
    public let code: String
    public let priority: String
    public let dictFileName: String
    public let dictDisplayName: String

    public init(
        word: String,
        code: String,
        priority: String,
        dictFileName: String,
        dictDisplayName: String
    ) {
        self.id = "\(dictFileName)|\(code)|\(word)|\(priority)"
        self.word = word
        self.code = code
        self.priority = priority
        self.dictFileName = dictFileName
        self.dictDisplayName = dictDisplayName
    }
}

/// 词条在全词库中的归属位置（词库与分组）
public struct WordLocation: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let dictFileName: String
    public let dictDisplayName: String
    public let groupName: String?

    public init(dictFileName: String, dictDisplayName: String, groupName: String?) {
        self.id = "\(dictFileName)|\(groupName ?? "")"
        self.dictFileName = dictFileName
        self.dictDisplayName = dictDisplayName
        self.groupName = groupName
    }

    /// 展示用归属标签（如「用户词库 · 常用」或「极点主表」）
    public var displayLabel: String {
        if let groupName, !groupName.isEmpty {
            return "\(dictDisplayName) · \(groupName)"
        }
        return dictDisplayName
    }
}

/// 单个词库的结构与词条统计摘要（供菜单栏词库胶囊页零磁盘开销即时展示）
public struct DictSummary: Equatable, Sendable {
    public struct GroupStat: Identifiable, Equatable, Sendable {
        public var id: String { name }
        public let name: String
        public let wordCount: Int

        public init(name: String, wordCount: Int) {
            self.name = name
            self.wordCount = wordCount
        }
    }

    public let fileName: String
    public let totalWordCount: Int
    public let isGrouped: Bool
    public let groups: [GroupStat]

    public init(fileName: String, totalWordCount: Int, isGrouped: Bool, groups: [GroupStat]) {
        self.fileName = fileName
        self.totalWordCount = totalWordCount
        self.isGrouped = isGrouped
        self.groups = groups
    }
}

/// 全词库内存索引：支持跨词库同码预览、已知词判定与词条归属（词库/分组）反查
public struct DictIndex: Sendable {
    /// 全词库已收录词条集合
    public let knownWords: Set<String>
    /// 按文件名索引的单表结构摘要
    private let summaryMap: [String: DictSummary]
    /// 按编码聚合的同码映射表
    private let codeMap: [String: [CodeMatch]]
    /// 按词条聚合的归属位置映射表（词条 -> 所在词库及分组列表）
    private let locationMap: [String: [WordLocation]]
    /// 纯英文词条小写兜底映射表（避免大小写差异导致误判为未收录）
    private let lowercasedLocationMap: [String: [WordLocation]]

    public init(dicts: [(info: DictFileInfo, dict: RimeDict)]) {
        var words = Set<String>()
        var summaries: [String: DictSummary] = [:]
        var codes: [String: [CodeMatch]] = [:]
        var locations: [String: [WordLocation]] = [:]
        var lowerLocations: [String: [WordLocation]] = [:]

        func indexEntry(_ entry: WordEntry, info: DictFileInfo, groupName: String?) {
            words.insert(entry.word)
            let match = CodeMatch(
                word: entry.word,
                code: entry.code,
                priority: entry.priority,
                dictFileName: info.fileName,
                dictDisplayName: info.displayName
            )
            codes[entry.code, default: []].append(match)

            let loc = WordLocation(
                dictFileName: info.fileName,
                dictDisplayName: info.displayName,
                groupName: groupName
            )
            if locations[entry.word]?.contains(loc) != true {
                locations[entry.word, default: []].append(loc)
            }
            if WubiEncoder.isPureEnglishWord(entry.word) {
                let key = entry.word.lowercased()
                if lowerLocations[key]?.contains(loc) != true {
                    lowerLocations[key, default: []].append(loc)
                }
            }
        }

        for item in dicts {
            switch item.dict.body {
            case .normal(let entries):
                summaries[item.info.fileName] = DictSummary(
                    fileName: item.info.fileName,
                    totalWordCount: entries.count,
                    isGrouped: false,
                    groups: []
                )
                for entry in entries {
                    indexEntry(entry, info: item.info, groupName: nil)
                }
            case .grouped(let groups):
                let groupStats = groups.map {
                    DictSummary.GroupStat(name: $0.name, wordCount: $0.words.count)
                }
                summaries[item.info.fileName] = DictSummary(
                    fileName: item.info.fileName,
                    totalWordCount: groups.reduce(0) { $0 + $1.words.count },
                    isGrouped: true,
                    groups: groupStats
                )
                for group in groups {
                    for entry in group.words {
                        indexEntry(entry, info: item.info, groupName: group.name)
                    }
                }
            }
        }

        self.knownWords = words
        self.summaryMap = summaries
        self.codeMap = codes
        self.locationMap = locations
        self.lowercasedLocationMap = lowerLocations
    }

    /// 获取指定词库文件的词条与分组摘要
    public func summary(forFileName fileName: String) -> DictSummary? {
        summaryMap[fileName]
    }

    /// 查询与指定编码完全相同的所有跨词库词条
    public func matches(forCode code: String) -> [CodeMatch] {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return codeMap[trimmed] ?? []
    }

    /// 判断词条是否已被任一词库收录
    public func containsWord(_ word: String) -> Bool {
        knownWords.contains(word)
    }

    /// 反查词条所在的全部词库与分组位置（纯英文词支持不区分大小写兜底匹配）
    public func locations(forWord word: String) -> [WordLocation] {
        if let exact = locationMap[word], !exact.isEmpty {
            return exact
        }
        if WubiEncoder.isPureEnglishWord(word) {
            return lowercasedLocationMap[word.lowercased()] ?? []
        }
        return []
    }
}
