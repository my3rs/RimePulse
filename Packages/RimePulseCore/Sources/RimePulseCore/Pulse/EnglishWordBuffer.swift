import Foundation

/// 纯内存英文词捕获状态机（与系统 CGEventTap 解耦，100% 可单元测试）
/// 支持打字中退格修正、结算后短时撤销窗口（默认 2 秒）以及修饰键/安全输入框清空
public struct EnglishWordBuffer: Sendable {
    /// 待提交的刚结算单词（用于支持按空格后 2 秒内退格撤销错词）
    public struct PendingWord: Equatable, Sendable {
        public let word: String
        public let settledAt: Date
    }

    public let minLength: Int
    public let maxLength: Int
    /// 结算后允许退格撤销的窗口时长（秒）
    public let undoWindow: TimeInterval

    private var buffer: [Character] = []
    /// 当前词在输入过程中是否已因超长/非法字符而作废（需等待下一个分隔符重置）
    private var isCurrentWordPoisoned: Bool = false
    private(set) public var pendingWord: PendingWord?

    public init(minLength: Int = 4, maxLength: Int = 31, undoWindow: TimeInterval = 2.0) {
        self.minLength = minLength
        self.maxLength = maxLength
        self.undoWindow = undoWindow
    }

    /// 输入普通字符：若上一个 pending 词已就绪则顺带提交返回
    public mutating func appendCharacter(_ char: Character, at now: Date = Date()) -> String? {
        guard Self.isWordCharacter(char) else {
            return handleDelimiter(at: now)
        }

        // 开始输入新词时，若之前有待提交词，说明用户没有回头删改，安全提交它
        let committed = commitPendingIfAny()

        if isCurrentWordPoisoned {
            return committed
        }

        buffer.append(char)
        if buffer.count > maxLength {
            buffer.removeAll(keepingCapacity: true)
            isCurrentWordPoisoned = true
        }
        return committed
    }

    /// 处理普通退格键（无修饰键）
    public mutating func handleBackspace(at now: Date = Date()) {
        if !buffer.isEmpty {
            buffer.removeLast()
            return
        }

        if isCurrentWordPoisoned {
            // 超长作废状态下按退格仍保持作废直到分隔符
            return
        }

        // 缓冲为空时按退格：若在撤销窗口内，直接撤销刚结算的错词
        if let pending = pendingWord, now.timeIntervalSince(pending.settledAt) <= undoWindow {
            pendingWord = nil
        }
    }

    /// 遇到空格、回车、标点等词边界：结算当前缓冲进入待提交窗口
    public mutating func handleDelimiter(at now: Date = Date()) -> String? {
        let committed = commitPendingIfAny()

        defer {
            buffer.removeAll(keepingCapacity: true)
            isCurrentWordPoisoned = false
        }

        guard !isCurrentWordPoisoned, !buffer.isEmpty else {
            return committed
        }

        let candidate = String(buffer)
        if isValidEnglishWord(candidate) {
            pendingWord = PendingWord(word: candidate, settledAt: now)
        }
        return committed
    }

    /// 遇到修饰键快捷键、方向键、鼠标点击、切换应用或安全输入框时作废当前缓冲
    /// - Parameter clearPending: 是否连带丢弃待提交词（处于密码输入框时应传 true）
    public mutating func invalidate(clearPending: Bool = false) -> String? {
        buffer.removeAll(keepingCapacity: true)
        isCurrentWordPoisoned = false
        if clearPending {
            pendingWord = nil
            return nil
        }
        return commitPendingIfAny()
    }

    /// 检查并提交已超过撤销窗口的待提交词（可由后台定时触发）
    public mutating func flushExpiredPending(at now: Date = Date()) -> String? {
        guard let pending = pendingWord,
              now.timeIntervalSince(pending.settledAt) >= undoWindow else {
            return nil
        }
        pendingWord = nil
        return pending.word
    }

    private mutating func commitPendingIfAny() -> String? {
        guard let pending = pendingWord else { return nil }
        pendingWord = nil
        return pending.word
    }

    private static func isWordCharacter(_ char: Character) -> Bool {
        guard let scalar = char.unicodeScalars.first, char.unicodeScalars.count == 1, scalar.isASCII else {
            return false
        }
        let v = scalar.value
        return (65...90).contains(v)     // A-Z
            || (97...122).contains(v)    // a-z
            || (48...57).contains(v)     // 0-9
            || v == 45                   // '-'
            || v == 95                   // '_'
    }

    /// 校验是否为有价值的英文词（首字符为字母、长度达标、至少含 2 个字母、不以连字符/下划线结尾）
    public static func isValidEnglishWord(
        _ word: String,
        minLength: Int = 4,
        maxLength: Int = 31
    ) -> Bool {
        guard word.count >= minLength, word.count <= maxLength else { return false }
        guard let first = word.first, first.isASCII, first.isLetter else { return false }
        guard let last = word.last, last != "-", last != "_" else { return false }

        var letterCount = 0
        for ch in word where ch.isASCII && ch.isLetter {
            letterCount += 1
        }
        return letterCount >= 2
    }

    /// 从 Rime 上屏文本中提取合法的英文单词（支持用户通过 Rime 直接回车上屏英文）
    public static func extractEnglishWords(
        from text: String,
        minLength: Int = 4,
        maxLength: Int = 31
    ) -> [String] {
        var results: [String] = []
        var seen = Set<String>()
        var current: [Character] = []

        func flushToken() {
            guard !current.isEmpty else { return }
            let token = String(current)
            current.removeAll(keepingCapacity: true)
            if isValidEnglishWord(token, minLength: minLength, maxLength: maxLength),
               seen.insert(token).inserted {
                results.append(token)
            }
        }

        for char in text {
            if isWordCharacter(char) {
                current.append(char)
            } else {
                flushToken()
            }
        }
        flushToken()
        return results
    }

    private func isValidEnglishWord(_ word: String) -> Bool {
        Self.isValidEnglishWord(word, minLength: minLength, maxLength: maxLength)
    }
}
