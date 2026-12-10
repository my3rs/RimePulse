import Foundation
import Testing
@testable import RimePulseCore

@Suite("Pulse 核心算法与 SQLite 存储测试")
struct PulseCoreTests {

    // MARK: - EnglishWordBuffer 测试

    @Test("英文词缓冲：支持打字中退格修正与空格结算")
    func englishBufferBackspaceFix() {
        var buffer = EnglishWordBuffer(minLength: 4, maxLength: 31, undoWindow: 2.0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        // 误打 Antigrv -> 退格删掉 v -> 补打 avity -> 空格结算
        for ch in "Antigrv" {
            #expect(buffer.appendCharacter(ch, at: t0) == nil)
        }
        buffer.handleBackspace(at: t0)
        for ch in "avity" {
            #expect(buffer.appendCharacter(ch, at: t0) == nil)
        }
        #expect(buffer.handleDelimiter(at: t0) == nil)
        #expect(buffer.pendingWord?.word == "Antigravity")

        // 超过 2 秒后 flush 提交
        let committed = buffer.flushExpiredPending(at: t0.addingTimeInterval(2.1))
        #expect(committed == "Antigravity")
        #expect(buffer.pendingWord == nil)
    }

    @Test("英文词缓冲：空格结算后 2 秒内退格可撤销错词")
    func englishBufferUndoWithinWindow() {
        var buffer = EnglishWordBuffer(minLength: 4, maxLength: 31, undoWindow: 2.0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        for ch in "Antigrvity" {
            _ = buffer.appendCharacter(ch, at: t0)
        }
        _ = buffer.handleDelimiter(at: t0)
        #expect(buffer.pendingWord?.word == "Antigrvity")

        // 0.8 秒后按退格，应撤销刚结算的错词
        buffer.handleBackspace(at: t0.addingTimeInterval(0.8))
        #expect(buffer.pendingWord == nil)
        #expect(buffer.flushExpiredPending(at: t0.addingTimeInterval(5.0)) == nil)
    }

    @Test("英文词缓冲：密码框清空与短词/纯数字过滤")
    func englishBufferPrivacyAndFiltering() {
        var buffer = EnglishWordBuffer()
        let t0 = Date(timeIntervalSince1970: 1_000)

        // 短词（3 字母）应过滤
        for ch in "abc" { _ = buffer.appendCharacter(ch, at: t0) }
        _ = buffer.handleDelimiter(at: t0)
        #expect(buffer.pendingWord == nil)

        // 纯数字应过滤
        for ch in "20261204" { _ = buffer.appendCharacter(ch, at: t0) }
        _ = buffer.handleDelimiter(at: t0)
        #expect(buffer.pendingWord == nil)

        // 合法词进入 pending 后遇到密码框清空应彻底丢弃
        for ch in "SwiftUI" { _ = buffer.appendCharacter(ch, at: t0) }
        _ = buffer.handleDelimiter(at: t0)
        #expect(buffer.pendingWord?.word == "SwiftUI")
        #expect(buffer.invalidate(clearPending: true) == nil)
        #expect(buffer.pendingWord == nil)
    }

    // MARK: - ChineseNGramExtractor 测试

    @Test("中文 N-gram：1.5 秒内连续上屏拼接提取，超时或标点切段并过滤虚词边界")
    func chineseNGramExtraction() {
        var extractor = ChineseNGramExtractor(maxInterval: 1.5, minLength: 2, maxLength: 6)
        let t0 = Date(timeIntervalSince1970: 1_000)

        // 连续 0.5 秒内拼出「鼠须管词库」
        #expect(extractor.ingest(text: "鼠须管", at: t0).isEmpty)
        #expect(extractor.ingest(text: "词库", at: t0.addingTimeInterval(0.5)).isEmpty)

        // 遇到标点切段
        let extracted = extractor.ingest(text: "，的测试", at: t0.addingTimeInterval(0.8))
        #expect(extracted.contains("鼠须管"))
        #expect(extracted.contains("词库"))
        #expect(extracted.contains("鼠须管词库"))

        // 结算剩余「的测试」，虚词“的”开头的“的测”“的测试”应被过滤，保留“测试”
        let tail = extractor.flush()
        #expect(tail == ["测试"])
    }

    @Test("通道 1 Rime 上屏文本可同步提取中英混排中的合法英文词")
    func rimeCommitEnglishExtraction() {
        let words = EnglishWordBuffer.extractEnglishWords(from: "我在用 Antigravity 和 SwiftUI 写代码 123 ab")
        #expect(words == ["Antigravity", "SwiftUI"])
    }

    // MARK: - FrequencyStore (SQLite3) 测试

    @Test("FrequencyStore：记录累加、阈值筛选、忽略防复发、每日统计与陈旧清理")
    func frequencyStoreLifecycle() async throws {
        let store = try FrequencyStore(path: ":memory:")
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        // 记录 3 次 Antigravity 与 2 次 SwiftUI
        try await store.recordBatch([
            ("Antigravity", .english),
            ("Antigravity", .english),
            ("Antigravity", .english),
            ("SwiftUI", .english),
            ("SwiftUI", .english)
        ], at: t0)

        let top = try await store.fetchActiveCandidates(minCount: 3)
        #expect(top.count == 1)
        #expect(top[0].word == "Antigravity")
        #expect(top[0].count == 3)

        // 忽略 Antigravity 后即使再次记录也不应重新回到 active
        try await store.markStatus(word: "Antigravity", status: .ignored)
        try await store.record(word: "Antigravity", kind: .english, at: t0.addingTimeInterval(60))
        let afterIgnore = try await store.fetchActiveCandidates(minCount: 1)
        #expect(afterIgnore.map(\.word) == ["SwiftUI"])

        // 每日统计应返回连续 7 天且最后一天英文计数为 6
        let daily = try await store.fetchDailyStats(days: 7, now: t0)
        #expect(daily.count == 7)
        #expect(daily.last?.englishCount == 6)

        // 20 天后清理低频词（count <= 1）：先插一个 1 次词验证被清理
        try await store.record(word: "typoOnce", kind: .english, at: t0)
        let pruned = try await store.pruneStaleLowFrequency(
            olderThanDays: 14,
            maxCount: 1,
            now: t0.addingTimeInterval(20 * 86_400)
        )
        #expect(pruned == 1)
    }

    @Test("InputSpeedTracker：连续输入累加活跃时长，停顿不拉低速度并计算峰值 CPM")
    func inputSpeedTrackerBehavior() {
        var tracker = InputSpeedTracker()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let r1 = tracker.record(charCount: 2, at: t0)
        #expect(r1.activeSeconds > 0 && r1.activeSeconds <= 1.5)
        #expect(r1.instantCPM == 0) // 单点不足 2 秒跨度不计峰值

        let r2 = tracker.record(charCount: 4, at: t0.addingTimeInterval(2.0))
        #expect(abs(r2.activeSeconds - 2.0) < 0.001)
        #expect(r2.instantCPM > 150) // 2 秒内 6 字 = 180 CPM

        // 停顿 30 秒后继续输入，不应把 30 秒计入活跃时长
        let r3 = tracker.record(charCount: 2, at: t0.addingTimeInterval(32.0))
        #expect(r3.activeSeconds <= 1.5)
    }

    @Test("FrequencyStore 看板统计：输入总量、速度聚合与全量高频词时间范围过滤")
    func dashboardMetricsAndFrequentWords() async throws {
        let store = try FrequencyStore(path: ":memory:")
        let today = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01
        let yesterday = today.addingTimeInterval(-86_400)

        try await store.recordInputActivity(
            words: ["鼠须管", "SwiftUI"],
            charCount: 10,
            wordCount: 2,
            activeSeconds: 6.0,
            peakCPM: 120,
            at: yesterday
        )
        try await store.recordInputActivity(
            words: ["鼠须管", "鼠须管", "输入法"],
            charCount: 9,
            wordCount: 3,
            activeSeconds: 9.0,
            peakCPM: 95,
            at: today
        )

        // 今日汇总
        let todaySummary = try await store.fetchDashboardSummary(days: 1, now: today)
        #expect(todaySummary.totalChars == 9)
        #expect(todaySummary.totalWords == 3)
        #expect(todaySummary.peakCPM == 95)

        // 全部汇总
        let allSummary = try await store.fetchDashboardSummary(days: nil, now: today)
        #expect(allSummary.totalChars == 19)
        #expect(allSummary.totalWords == 5)
        #expect(allSummary.peakCPM == 120)

        // 高频词聚合（不区分中英文）
        let topAll = try await store.fetchTopFrequentWords(days: nil, limit: 10, now: today)
        #expect(topAll.first?.word == "鼠须管")
        #expect(topAll.first?.count == 3)
        #expect(topAll.count == 3)

        // 近 7 天趋势应补齐 7 天，今日分时趋势应补齐 24 小时
        let daily = try await store.fetchDailyInputMetrics(days: 7, now: today)
        #expect(daily.count == 7)
        #expect(daily.last?.charCount == 9)

        let hourly = try await store.fetchTodayHourlyMetrics(now: today)
        #expect(hourly.count == 24)
        #expect(hourly.reduce(0) { $0 + $1.charCount } == 9)

        // 清空首页统计应仅清空看板两表
        try await store.clearDashboardStats()
        let afterClear = try await store.fetchDashboardSummary(days: nil, now: today)
        #expect(afterClear.totalChars == 0)
        #expect(try await store.fetchTopFrequentWords(days: nil, limit: 10, now: today).isEmpty)
    }

    @Test("菜单栏看板聚合查询：多时间跨度字数概览、新词处理率与紧凑数字格式化")
    func menuBarHorizonAndCandidateSummary() async throws {
        let store = try FrequencyStore(path: ":memory:")
        let today = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01

        // 分别写入今日、3 天前、20 天前、120 天前的输入量
        try await store.recordInputActivity(words: ["今日词"], charCount: 400, wordCount: 10, activeSeconds: 120, peakCPM: 180, at: today)
        try await store.recordInputActivity(words: ["本周词"], charCount: 600, wordCount: 15, activeSeconds: 180, peakCPM: 160, at: today.addingTimeInterval(-3 * 86_400))
        try await store.recordInputActivity(words: ["本月词"], charCount: 2_000, wordCount: 50, activeSeconds: 600, peakCPM: 150, at: today.addingTimeInterval(-20 * 86_400))
        try await store.recordInputActivity(words: ["本年词"], charCount: 7_000, wordCount: 140, activeSeconds: 1_800, peakCPM: 170, at: today.addingTimeInterval(-120 * 86_400))

        let horizon = try await store.fetchInputHorizonOverview(now: today)
        #expect(horizon.dayChars == 400)
        #expect(horizon.weekChars == 1_000)
        #expect(horizon.monthChars == 3_000)
        #expect(horizon.yearChars == 10_000)

        // 候选词状态统计：1 条待处理达标、1 条已加词、1 条已忽略、1 条未达阈值
        try await store.recordBatch([
            ("新词甲", .chinese), ("新词甲", .chinese), ("新词甲", .chinese),
            ("新词乙", .chinese), ("新词乙", .chinese), ("新词乙", .chinese),
            ("噪音丙", .english), ("噪音丙", .english), ("噪音丙", .english),
            ("低频丁", .chinese)
        ], at: today)
        try await store.markStatus(word: "新词乙", status: .added)
        try await store.markStatus(word: "噪音丙", status: .ignored)

        let statusSummary = try await store.fetchCandidateStatusSummary(minCount: 3)
        #expect(statusSummary.activeCount == 1)
        #expect(statusSummary.addedCount == 1)
        #expect(statusSummary.ignoredCount == 1)
        #expect(abs(statusSummary.processedRatio - (2.0 / 3.0)) < 0.001)

        // 紧凑格式化校验
        #expect(CompactCountFormatter.format(850) == "850")
        #expect(CompactCountFormatter.format(2_620) == "2.6K")
        #expect(CompactCountFormatter.format(10_000) == "10K")
        #expect(CompactCountFormatter.format(1_947_000) == "1.9M")
    }
}
