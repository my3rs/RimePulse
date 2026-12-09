import Foundation

/// 中文未收录词 N-gram 提取器
/// 将连续时间间隔 <= 1.5 秒的纯中文上屏片段拼接为短句，提取 2~6 字候选词组并做基础虚词去噪
public struct ChineseNGramExtractor: Sendable {
    public let maxInterval: TimeInterval
    public let minLength: Int
    public let maxLength: Int

    private var segmentChars: [Character] = []
    private var lastCommitTime: Date?

    /// 常见边界停用虚词：以这些单字开头或结尾的 N-gram 通常是语法碎片而非稳定词组
    private static let boundaryStopChars: Set<Character> = [
        "的", "了", "在", "是", "我", "你", "他", "她", "它", "们",
        "这", "那", "和", "与", "就", "都", "也", "还", "把", "被",
        "让", "给", "对", "从", "到", "着", "过", "吧", "吗", "呢",
        "啊", "哦", "嗯", "呀", "嘛", "很", "太", "更", "最", "又",
        "再", "才", "只", "却", "而", "但", "并", "且", "或", "若"
    ]

    public init(maxInterval: TimeInterval = 1.5, minLength: Int = 2, maxLength: Int = 6) {
        self.maxInterval = maxInterval
        self.minLength = minLength
        self.maxLength = maxLength
    }

    /// 喂入一条 Rime 上屏事件，若触发切段则返回本段提取出的去重 N-gram 候选词
    public mutating func ingest(text: String, at timestamp: Date) -> [String] {
        var emitted: [String] = []

        // 超过时间间隔先结算上一段
        if let last = lastCommitTime, timestamp.timeIntervalSince(last) > maxInterval {
            emitted.append(contentsOf: flush())
        }
        lastCommitTime = timestamp

        // 逐字符扫描：纯汉字拼入当前段，遇到标点/英文/空白立即切段
        for char in text {
            if Self.isCJKUnifiedIdeograph(char) {
                segmentChars.append(char)
                // 防止超长无标点段落占用过多内存
                if segmentChars.count >= 64 {
                    emitted.append(contentsOf: flush())
                }
            } else {
                if !segmentChars.isEmpty {
                    emitted.append(contentsOf: flush())
                }
            }
        }

        return emitted
    }

    /// 强制结算当前缓冲片段（例如定时刷新或文件流读取完毕时调用）
    public mutating func flush() -> [String] {
        guard segmentChars.count >= minLength else {
            segmentChars.removeAll(keepingCapacity: true)
            return []
        }

        let chars = segmentChars
        segmentChars.removeAll(keepingCapacity: true)

        var seen = Set<String>()
        var results: [String] = []
        let upperBound = min(maxLength, chars.count)

        for length in minLength...upperBound {
            for start in 0...(chars.count - length) {
                let first = chars[start]
                let last = chars[start + length - 1]
                // 跳过虚词边界碎片
                if Self.boundaryStopChars.contains(first) || Self.boundaryStopChars.contains(last) {
                    continue
                }
                let phrase = String(chars[start..<(start + length)])
                if seen.insert(phrase).inserted {
                    results.append(phrase)
                }
            }
        }

        return results
    }

    /// 判断字符是否为 CJK 统一表意文字（含扩展区生僻字）
    private static func isCJKUnifiedIdeograph(_ char: Character) -> Bool {
        guard let scalar = char.unicodeScalars.first, char.unicodeScalars.count == 1 else {
            return false
        }
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x20000...0x2A6DF).contains(v)
            || (0x2A700...0x2EBEF).contains(v)
    }
}
