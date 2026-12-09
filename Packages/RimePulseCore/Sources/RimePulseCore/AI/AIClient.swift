import Foundation

/// OpenAI 兼容接口配置
public struct AIConfig: Equatable, Sendable {
    public var baseURL: String
    public var apiKey: String
    public var model: String

    public init(baseURL: String, apiKey: String, model: String) {
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 判断配置是否基本完整（本地 Ollama 允许 apiKey 为空）
    public var isConfigured: Bool {
        !baseURL.isEmpty && !model.isEmpty
    }

    /// 规范化生成 `/chat/completions` 接口 URL
    public func chatCompletionsURL() -> URL? {
        var trimmed = baseURL
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }
        return URL(string: "\(trimmed)/chat/completions")
    }
}

/// AI 对单条候选新词的去噪评审与分组推荐结果
public struct AICandidateReview: Identifiable, Equatable, Codable, Sendable {
    public var id: String { word }
    public let word: String
    /// `true` 表示值得收录的完整词；`false` 表示残缺碎片或无意义噪音，建议忽略
    public let keep: Bool
    /// 简短判断理由
    public let reason: String
    /// 当 keep = true 时，AI 从现有分组列表中推荐的目标分组名（可选）
    public let suggestedGroup: String?

    public init(word: String, keep: Bool, reason: String, suggestedGroup: String? = nil) {
        self.word = word
        self.keep = keep
        self.reason = reason
        self.suggestedGroup = suggestedGroup
    }
}

/// AI 服务错误定义
public enum AIClientError: LocalizedError, Equatable, Sendable {
    case invalidConfiguration(String)
    case httpError(statusCode: Int, message: String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let detail):
            return "AI 配置无效：\(detail)"
        case .httpError(let statusCode, let message):
            return message.isEmpty
                ? "AI 接口请求失败（HTTP \(statusCode)）"
                : "AI 接口请求失败（HTTP \(statusCode)）：\(message)"
        case .invalidResponse(let detail):
            return "无法解析 AI 返回内容：\(detail)"
        }
    }
}

/// 轻量级 OpenAI 兼容协议客户端（零第三方依赖，基于系统 URLSession）
public enum AIClient {
    /// 测试当前配置是否能正常连通
    public static func testConnection(config: AIConfig) async throws -> String {
        let reply = try await sendChatCompletion(
            config: config,
            systemPrompt: "你是一个连接检测助手。只回复 OK。",
            userPrompt: "ping",
            temperature: 0.0
        )
        return reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 调用 AI 对候选新词列表进行筛选去噪，并顺带从现有分组列表中推荐目标分组
    /// - Parameters:
    ///   - words: 待审核的候选词列表
    ///   - codeHints: 本地词库反查到的编码映射（如 `["wftc": ["什么"]]`），辅助 AI 零幻觉识别五笔编码
    ///   - availableGroups: 默认目标词库现有的分组名称列表（为空时不推荐分组）
    ///   - config: AI 接口配置
    public static func reviewCandidates(
        _ words: [String],
        codeHints: [String: [String]] = [:],
        availableGroups: [String] = [],
        config: AIConfig
    ) async throws -> [AICandidateReview] {
        guard !words.isEmpty else { return [] }

        let groupInstruction: String
        if availableGroups.isEmpty {
            groupInstruction = ""
        } else {
            let groupList = availableGroups.joined(separator: "、")
            groupInstruction = "\n- 当 keep = true 时，请从以下现有分组中选择最合适的一个填入 suggestedGroup（无合适匹配则填 null）：\(groupList)。"
        }

        let systemPrompt = """
        你是中文五笔与中英文输入法词库审核助手。
        用户会提供一个待审核的候选新词列表（来源于日常打字统计），部分纯字母词会附带本地词库反查出的五笔编码对应词。
        请逐条判断每个词条是否值得收录进个人输入法词库：
        - keep = true：语义完整、日常高频有价值的中文词组、专业术语、人名地名、常见英文词或技术专有名词（注意：像 code、work、data 这类本身就是常见英文词的，即使恰好有五笔编码匹配也应保留）。
        - keep = false：
          1. 跨词拼接的残缺片段（如“微前”“正在开”“一个新”）；
          2. 误录的五笔/拼音输入编码（不是有意义的英文词，且附带了本地编码对应词，reason 请写明如“「什么」的五笔编码”）；
          3. 明显拼写错误的随机字符或无意义碎片。\(groupInstruction)
        严格只输出 JSON 数组，不要输出任何额外解释或前后缀文字，格式如下：
        [{"word":"微前端","keep":true,"reason":"完整技术术语","suggestedGroup":"常用技术"},{"word":"wftc","keep":false,"reason":"「什么」的五笔编码","suggestedGroup":null}]
        """

        let formattedLines = words.map { word -> String in
            if let matched = codeHints[word], !matched.isEmpty {
                return "\(word)（本地词库编码对应：\(matched.joined(separator: "、"))）"
            }
            return word
        }
        let userPrompt = "请审核以下候选词条（共 \(words.count) 条）：\n" + formattedLines.joined(separator: "\n")

        let content = try await sendChatCompletion(
            config: config,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            temperature: 0.1
        )
        return try parseReviewJSON(content, allowedWords: Set(words))
    }

    /// 容错解析 AI 返回的 JSON 数组（自动剥离 Markdown 代码块围栏，过滤模型幻觉编造的词）
    public static func parseReviewJSON(
        _ rawContent: String,
        allowedWords: Set<String>? = nil
    ) throws -> [AICandidateReview] {
        let cleaned = extractJSONArrayText(from: rawContent)
        guard let data = cleaned.data(using: .utf8) else {
            throw AIClientError.invalidResponse("返回文本编码无效")
        }

        do {
            let decoded = try JSONDecoder().decode([AICandidateReview].self, from: data)
            if let allowedWords {
                return decoded.filter { allowedWords.contains($0.word) }
            }
            return decoded
        } catch {
            throw AIClientError.invalidResponse(error.localizedDescription)
        }
    }

    // MARK: - 内部请求与解析辅助

    private static func sendChatCompletion(
        config: AIConfig,
        systemPrompt: String,
        userPrompt: String,
        temperature: Double
    ) async throws -> String {
        guard let url = config.chatCompletionsURL() else {
            throw AIClientError.invalidConfiguration("请检查 Base URL 格式是否正确")
        }
        guard !config.model.isEmpty else {
            throw AIClientError.invalidConfiguration("请填写模型名称")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.apiKey.isEmpty {
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }

        let payload = ChatRequest(
            model: config.model,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: userPrompt)
            ],
            temperature: temperature
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIClientError.invalidResponse("非 HTTP 响应")
        }

        guard (200...299).contains(http.statusCode) else {
            let errText = extractErrorMessage(from: data)
            throw AIClientError.httpError(statusCode: http.statusCode, message: errText)
        }

        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        guard let content = decoded.choices.first?.message.content, !content.isEmpty else {
            throw AIClientError.invalidResponse("模型返回内容为空")
        }
        return content
    }

    /// 从可能包含 ```json ... ``` 或说明文字的文本中提取最外层 `[...]` JSON 数组
    private static func extractJSONArrayText(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "["),
           let end = trimmed.lastIndex(of: "]"),
           start <= end {
            return String(trimmed[start...end])
        }
        return trimmed
    }

    private static func extractErrorMessage(from data: Data) -> String {
        struct ErrorEnvelope: Decodable {
            struct Detail: Decodable { let message: String? }
            let error: Detail?
        }
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data),
           let msg = envelope.error?.message, !msg.isEmpty {
            return msg
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return String(raw.prefix(160))
    }

    private struct ChatRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }
        let model: String
        let messages: [Message]
        let temperature: Double
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
        }
        let choices: [Choice]
    }
}
