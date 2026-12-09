import Foundation

/// 英文词条自动编码策略
public enum EnglishCodeStrategy: Equatable, Sendable {
    /// 全小写完整拼写（例如 `Antigravity` -> `antigravity`）
    case fullLowercase
    /// 取全小写前 N 码（例如 `prefix(4)`：`Antigravity` -> `anti`）
    case prefix(Int)
}

/// 五笔自动取码器与英文词条编码建议器
/// 规则对齐 86/98/新世纪五笔通用词组取码规范
public struct WubiEncoder: Sendable {
    /// 常规单字映射（优先保留编码长度 >= 2 的首次出现编码）
    public let charMap: [Character: String]
    /// 完整单字映射（键为 `"\(char)-\(code.count)"`，用于单字纠错）
    public let fullCharMap: [String: String]

    /// 从参考码表文档构建单字映射表
    public init(referenceDict: RimeDict) {
        self.init(entries: referenceDict.allWords)
    }

    /// 从词条数组构建单字映射表
    public init(entries: [WordEntry]) {
        var primary: [Character: String] = [:]
        var lockedLongCode: Set<Character> = []
        var full: [String: String] = [:]

        for entry in entries {
            // Swift String.count 按 Unicode 字形簇计数，天然正确处理生僻字代理对（如 𠮷）
            guard entry.word.count == 1, let char = entry.word.first else { continue }
            let code = entry.code.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.isEmpty else { continue }

            // 完整单字映射：记录各码长首次出现的编码
            let fullKey = "\(char)-\(code.count)"
            if full[fullKey] == nil {
                full[fullKey] = code
            }

            // 常规单字映射：优先锁定首个长度 >= 2 的编码，仅有 1 码时保留作为兜底
            if !lockedLongCode.contains(char) {
                if code.count >= 2 {
                    primary[char] = code
                    lockedLongCode.insert(char)
                } else if primary[char] == nil {
                    primary[char] = code
                }
            }
        }

        self.charMap = primary
        self.fullCharMap = full
    }

    /// 统一编码建议入口：纯英文词走英文策略，中文词走五笔取码
    public func suggestCode(
        for word: String,
        englishStrategy: EnglishCodeStrategy = .fullLowercase
    ) -> String? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if Self.isPureEnglishWord(trimmed) {
            return Self.encodeEnglish(trimmed, strategy: englishStrategy)
        }
        return encodeWubi(trimmed)
    }

    /// 纯五笔取码（单字 + 2字/3字/4字及以上词组）
    public func encodeWubi(_ word: String) -> String? {
        let chars = Array(word)
        guard !chars.isEmpty else { return nil }

        // 查找词条中所有字符的参考编码，若存在未收录字符则返回 nil
        var codes: [String] = []
        codes.reserveCapacity(chars.count)
        for char in chars {
            guard let code = charMap[char], !code.isEmpty else {
                return nil
            }
            codes.append(code)
        }

        switch codes.count {
        case 1:
            return codes[0]
        case 2:
            // 二字词：一字前二码 + 二字前二码
            return String(codes[0].prefix(2)) + String(codes[1].prefix(2))
        case 3:
            // 三字词：一二字前一码 + 三字前二码
            return String(codes[0].prefix(1))
                + String(codes[1].prefix(1))
                + String(codes[2].prefix(2))
        default:
            // 四字及以上：前三字各一码 + 末字一码
            return String(codes[0].prefix(1))
                + String(codes[1].prefix(1))
                + String(codes[2].prefix(1))
                + String(codes[codes.count - 1].prefix(1))
        }
    }

    /// 英文词条编码建议
    public static func encodeEnglish(
        _ word: String,
        strategy: EnglishCodeStrategy = .fullLowercase
    ) -> String? {
        let lowered = word
            .lowercased()
            .filter { $0.isASCII && $0.isLetter }
        guard !lowered.isEmpty else { return nil }

        switch strategy {
        case .fullLowercase:
            return lowered
        case .prefix(let length):
            guard length > 0 else { return nil }
            return String(lowered.prefix(length))
        }
    }

    /// 判断是否为纯 ASCII 英文词（允许含字母、数字、连字符、下划线，且至少包含 1 个字母）
    public static func isPureEnglishWord(_ word: String) -> Bool {
        var hasLetter = false
        for scalar in word.unicodeScalars {
            guard scalar.isASCII else { return false }
            let value = scalar.value
            let isLetter = (65...90).contains(value) || (97...122).contains(value)
            let isDigit = (48...57).contains(value)
            let isAllowedPunct = (value == 45 || value == 95) // '-' 或 '_'
            if isLetter {
                hasLetter = true
            } else if !(isDigit || isAllowedPunct) {
                return false
            }
        }
        return hasLetter
    }
}
