import Foundation
import Testing
@testable import RimePulseCore

@Suite("AIClient 配置与结构化输出解析测试")
struct AIClientTests {

    @Test("Base URL 规范化自动拼接 /chat/completions")
    func baseURLNormalization() {
        let c1 = AIConfig(baseURL: "https://api.deepseek.com/v1/", apiKey: "k", model: "deepseek-chat")
        #expect(c1.chatCompletionsURL()?.absoluteString == "https://api.deepseek.com/v1/chat/completions")

        let c2 = AIConfig(baseURL: "http://localhost:11434/v1/chat/completions", apiKey: "", model: "qwen2.5")
        #expect(c2.chatCompletionsURL()?.absoluteString == "http://localhost:11434/v1/chat/completions")
    }

    @Test("容错解析带 Markdown 围栏的 JSON 数组并过滤模型编造词")
    func parseReviewJSONWithFenceAndFilter() throws {
        let raw = """
        ```json
        [
          {"word": "微前端", "keep": true, "reason": "完整技术术语", "suggestedGroup": "常用技术"},
          {"word": "微前", "keep": false, "reason": "残缺片段"},
          {"word": "幻觉编造词", "keep": true, "reason": "不在原列表中"}
        ]
        ```
        """
        let reviews = try AIClient.parseReviewJSON(raw, allowedWords: ["微前端", "微前"])
        #expect(reviews.count == 2)
        #expect(reviews[0] == AICandidateReview(word: "微前端", keep: true, reason: "完整技术术语", suggestedGroup: "常用技术"))
        #expect(reviews[1] == AICandidateReview(word: "微前", keep: false, reason: "残缺片段", suggestedGroup: nil))
    }
}
