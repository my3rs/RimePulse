import Testing
@testable import RimePulseCore

@Suite("WubiEncoder 五笔取码与英文编码测试")
struct WubiEncoderTests {

    private func makeSampleEncoder() throws -> WubiEncoder {
        let raw = """
        ---
        name: wubi86_ref
        ...
        工\ta
        工\taaaa
        人\tw
        人\twwww
        中\tk
        中\tkhk
        国\tl
        国\tlgyi
        开\tga
        发\tntcy
        鼠\tvnu
        须\tedm
        管\ttpgn
        中\tkh
        𠮷\tfkfk
        独\tqtjy
        一\tg
        """
        let dict = try RimeDictParser.parse(raw)
        return WubiEncoder(referenceDict: dict)
    }

    @Test("单字映射优先保留长度 >= 2 的首次出现编码，仅有 1 码时兜底保留")
    func charMapPriorityAndFallback() throws {
        let encoder = try makeSampleEncoder()

        // “工”虽先出现一级简码 a，但应锁定后续首次出现的 >=2 码 aaaa
        #expect(encoder.charMap["工"] == "aaaa")
        // “中”先出现 khk，后续 kh 不应覆盖
        #expect(encoder.charMap["中"] == "khk")
        // “一”全表只有 1 码 g，应兜底保留
        #expect(encoder.charMap["一"] == "g")
        // 完整映射表保留不同码长
        #expect(encoder.fullCharMap["工-1"] == "a")
        #expect(encoder.fullCharMap["工-4"] == "aaaa")
        #expect(encoder.fullCharMap["中-2"] == "kh")
        #expect(encoder.fullCharMap["中-3"] == "khk")
    }

    @Test("二字词、三字词、四字及多字词五笔取码准确")
    func phraseEncodingRules() throws {
        let encoder = try makeSampleEncoder()

        // 单字
        #expect(encoder.encodeWubi("开") == "ga")
        // 二字词：ga + nt = gant
        #expect(encoder.encodeWubi("开发") == "gant")
        // 二字词：kh + lg = khlg
        #expect(encoder.encodeWubi("中国") == "khlg")
        // 三字词：v + e + tp = vetp
        #expect(encoder.encodeWubi("鼠须管") == "vetp")
        // 四字词：k + l + g + n = klgn
        #expect(encoder.encodeWubi("中国开发") == "klgn")
        // 五字词：前三字各一码 + 末字一码（k + l + g + t = klgt）
        #expect(encoder.encodeWubi("中国开鼠管") == "klgt")
    }

    @Test("生僻字（Unicode 代理对字符）取码正确")
    func rareCharacterSurrogatePair() throws {
        let encoder = try makeSampleEncoder()

        // 𠮷（U+20BB7）在 Swift 中为单个 Character
        #expect("𠮷".count == 1)
        #expect(encoder.encodeWubi("𠮷") == "fkfk")
        // 二字词：fk + qt = fkqt
        #expect(encoder.encodeWubi("𠮷独") == "fkqt")
    }

    @Test("包含未收录字符时返回 nil")
    func unknownCharacterReturnsNil() throws {
        let encoder = try makeSampleEncoder()
        #expect(encoder.encodeWubi("未知词") == nil)
    }

    @Test("英文词编码建议支持全小写与前缀截断两种策略")
    func englishWordSuggestions() throws {
        let encoder = try makeSampleEncoder()

        #expect(encoder.suggestCode(for: "Antigravity") == "antigravity")
        #expect(encoder.suggestCode(for: "SwiftUI") == "swiftui")
        #expect(encoder.suggestCode(for: "Antigravity", englishStrategy: .prefix(4)) == "anti")
        #expect(encoder.suggestCode(for: "Rime-Pulse", englishStrategy: .fullLowercase) == "rimepulse")
    }
}
