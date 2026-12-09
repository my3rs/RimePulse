import Foundation
import Testing
@testable import RimePulseCore

@Suite("RimeDictParser 解析与无损回写测试")
struct RimeDictParserTests {

    // MARK: - 普通模式 Round-trip 测试

    @Test("普通模式：解析与序列化 4 种字段组合完全无损往返")
    func normalModeRoundTrip() throws {
        let raw = """
        # Rime dictionary
        ---
        name: wubi86_jidian_user
        version: "2026.01"
        sort: by_weight
        ...
        工\taaaa
        式\taad\t100
        开发\tgane\t\t技术词
        鼠须管\tvnet\t500\tmacOS输入法
        """

        let dict = try RimeDictParser.parse(raw)
        #expect(!dict.isGroupMode)
        #expect(dict.totalWordCount == 4)

        guard case .normal(let words) = dict.body else {
            Issue.record("预期为普通模式")
            return
        }

        // 校验 4 种列组合解析准确，尤其是无权重但有备注的第 3 列不能错位
        #expect(words[0].word == "工" && words[0].code == "aaaa" && words[0].priority.isEmpty && words[0].note.isEmpty)
        #expect(words[1].word == "式" && words[1].code == "aad" && words[1].priority == "100" && words[1].note.isEmpty)
        #expect(words[2].word == "开发" && words[2].code == "gane" && words[2].priority.isEmpty && words[2].note == "技术词")
        #expect(words[3].word == "鼠须管" && words[3].code == "vnet" && words[3].priority == "500" && words[3].note == "macOS输入法")

        // Round-trip 往返一致性校验
        let serialized = RimeDictParser.serialize(dict)
        #expect(serialized == raw)
    }

    // MARK: - 分组模式 Round-trip 测试

    @Test("分组模式：解析与序列化保持分组名、双换行间隔与词条无损")
    func groupModeRoundTrip() throws {
        let raw = """
        ---
        name: wubi86_jidian_extra
        dict_grouped: true
        ...
        ## 常用技术
        开发\tgane\t100
        编程\txxte\t\t常用

        ## 英文专有名词
        Antigravity\tantigravity\t200\tAI工具
        SwiftUI\tswiftui
        """

        let dict = try RimeDictParser.parse(raw)
        #expect(dict.isGroupMode)

        guard case .grouped(let groups) = dict.body else {
            Issue.record("预期为分组模式")
            return
        }

        #expect(groups.count == 2)
        #expect(groups[0].name == "常用技术")
        #expect(groups[0].words.count == 2)
        #expect(groups[1].name == "英文专有名词")
        #expect(groups[1].words.count == 2)

        let serialized = RimeDictParser.serialize(dict)
        #expect(serialized == raw)
    }

    @Test("分组模式：未命名词条块自动归入未命名组，忽略单井号注释")
    func groupModeUnnamedAndComments() throws {
        let raw = """
        ---
        dict_grouped: true
        ...
        # 顶部单井号注释应忽略
        散落词\taaaa

        ## 正式组
        # 组内注释应忽略
        测试\tiyit
        """

        let dict = try RimeDictParser.parse(raw)
        guard case .grouped(let groups) = dict.body else {
            Issue.record("预期为分组模式")
            return
        }

        #expect(groups.count == 2)
        #expect(groups[0].name == "未命名")
        #expect(groups[0].words.map(\.word) == ["散落词"])
        #expect(groups[1].name == "正式组")
        #expect(groups[1].words.map(\.word) == ["测试"])
    }

    // MARK: - 边界与异常场景

    @Test("CRLF 换行兼容与头部注释中的省略号不误切")
    func crlfAndCommentEllipsisSafety() throws {
        let raw = "# 说明：支持...等符号\r\n---\r\nname: test\r\n...\r\n苹果\taji\r\n"
        let dict = try RimeDictParser.parse(raw)

        #expect(dict.header.contains("name: test"))
        #expect(dict.header.hasSuffix("..."))
        #expect(dict.totalWordCount == 1)
        #expect(dict.allWords.first?.code == "aji")
    }

    @Test("缺少 YAML 头部结束标记时抛出 missingHeaderEnd 错误")
    func missingHeaderEndThrows() {
        let invalid = "name: broken\n苹果\taji"
        #expect(throws: RimePulseError.missingHeaderEnd(fileName: nil)) {
            try RimeDictParser.parse(invalid)
        }
    }

    @Test("被注释掉的 dict_grouped: true 不触发分组模式")
    func commentedGroupFlagIgnored() throws {
        let raw = """
        ---
        # dict_grouped: true
        name: normal_dict
        ...
        苹果\taji
        """
        let dict = try RimeDictParser.parse(raw)
        #expect(!dict.isGroupMode)
    }

    // MARK: - 有序插入、排序与查重

    @Test("按编码字典序有序插入，同码按权重降序排前")
    func insertSortedOrder() throws {
        let raw = """
        ---
        name: test
        ...
        工\taaaa\t100
        中国\tkhlg\t50
        """
        var dict = try RimeDictParser.parse(raw)

        // 插入中间编码
        dict.insertSorted(WordEntry(word: "测试", code: "iyit", priority: "10"))
        // 同码更高权重应排在前面
        dict.insertSorted(WordEntry(word: "工业", code: "aaaa", priority: "200"))
        // 同码更低权重应排在后面
        dict.insertSorted(WordEntry(word: "工人", code: "aaaa", priority: "50"))
        // 最大编码应追加到末尾
        dict.insertSorted(WordEntry(word: "最后", code: "zzzz"))

        let words = dict.allWords.map(\.word)
        #expect(words == ["工业", "工", "工人", "测试", "中国", "最后"])
    }

    @Test("单表查重支持控制是否包含单字")
    func findDuplicates() throws {
        let raw = """
        ---
        name: dup_test
        ...
        工\ta
        工\taaaa
        开发\tgane
        开发\tgan
        唯一\tkwyg
        """
        let dict = try RimeDictParser.parse(raw)

        let multiOnly = dict.findDuplicateWords(includeSingleChar: false)
        #expect(multiOnly.keys.sorted() == ["开发"])

        let allDups = dict.findDuplicateWords(includeSingleChar: true)
        #expect(allDups.keys.sorted() == ["工", "开发"])
    }

    // MARK: - 分组管理与词条拖动排序

    @Test("分组支持重命名、合并、删除与拖动排序")
    func groupManagementOperations() throws {
        let raw = """
        ---
        dict_grouped: true
        ...
        ## 组A
        甲\tlhnh

        ## 组B
        乙\tnnl

        ## 组C
        丙\tgmw
        """
        var dict = try RimeDictParser.parse(raw)
        guard case .grouped(let initialGroups) = dict.body else {
            Issue.record("预期为分组模式")
            return
        }
        let idA = initialGroups[0].id
        let idB = initialGroups[1].id
        let idC = initialGroups[2].id

        // 1. 重命名
        let renamed = dict.renameGroup(id: idA, to: "甲组")
        #expect(renamed)
        // 2. 拖动排序：把最后一组拖到最前面
        let movedGroup = dict.moveGroups(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(movedGroup)
        if case .grouped(let afterMove) = dict.body {
            #expect(afterMove.map(\.name) == ["组C", "甲组", "组B"])
        }
        // 3. 合并：把 组B 合并进 甲组
        let movedCount = dict.mergeGroup(sourceID: idB, into: idA)
        #expect(movedCount == 1)
        if case .grouped(let afterMerge) = dict.body {
            #expect(afterMerge.map(\.name) == ["组C", "甲组"])
            #expect(afterMerge[1].words.map(\.word) == ["甲", "乙"])
        }
        // 4. 删除 组C
        let removed = dict.deleteGroup(id: idC)
        #expect(removed?.name == "组C")
        if case .grouped(let afterDelete) = dict.body {
            #expect(afterDelete.map(\.name) == ["甲组"])
        }
    }

    @Test("分组支持新增、防重名及空分组无损回写")
    func addGroupOperations() throws {
        let raw = """
        ---
        dict_grouped: true
        ...
        ## 常用
        测试\tiyit
        """
        var dict = try RimeDictParser.parse(raw)

        // 正常新增（带首尾空白自动裁剪）
        let created = dict.addGroup(name: "  专业术语  ")
        #expect(created?.name == "专业术语")
        #expect(created?.words.isEmpty == true)

        // 禁止空名与重名
        #expect(dict.addGroup(name: "   ") == nil)
        #expect(dict.addGroup(name: "专业术语") == nil)

        // 空分组序列化后再解析应完整保留
        let serialized = RimeDictParser.serialize(dict)
        let reparsed = try RimeDictParser.parse(serialized)
        if case .grouped(let groups) = reparsed.body {
            #expect(groups.map(\.name) == ["常用", "专业术语"])
            #expect(groups[1].words.isEmpty)
        } else {
            Issue.record("预期为分组模式")
        }

        // 普通模式词库不允许新增分组
        var normalDict = try RimeDictParser.parse("---\nname: normal\n...\n工\ta")
        #expect(normalDict.addGroup(name: "新分组") == nil)
    }

    @Test("词条支持单行与多选多行拖动排序（普通模式与分组模式）")
    func wordReorderingOperations() throws {
        let raw = """
        ---
        name: reorder_test
        ...
        一\tg
        二\tfg
        三\tdggg
        四\tlhng
        五\tgghg
        """
        var dict = try RimeDictParser.parse(raw)

        // 将第 0、2 行（一、三）一起拖到末尾（索引 5）
        let moved1 = dict.moveWords(fromOffsets: IndexSet([0, 2]), toOffset: 5)
        #expect(moved1)
        #expect(dict.allWords.map(\.word) == ["二", "四", "五", "一", "三"])

        // 将最后一行（三）拖到第 1 位
        let moved2 = dict.moveWords(fromOffsets: IndexSet(integer: 4), toOffset: 1)
        #expect(moved2)
        #expect(dict.allWords.map(\.word) == ["二", "三", "四", "五", "一"])
    }
}
