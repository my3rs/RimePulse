import Foundation
import Testing
@testable import RimePulseCore

@Suite("RimeDirectory、DictIndex 与 SquirrelDeployer 测试")
struct RimeServiceTests {

    @Test("扫描目录过滤有效 .dict.yaml 并应用内置别名与优先排序")
    func scanDictDirectory() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RimePulseTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 有效常用词库
        let userFile = tempDir.appendingPathComponent("wubi86_jidian_user.dict.yaml")
        try "---\nname: user\n...\n测试\tiyit".write(to: userFile, atomically: true, encoding: .utf8)

        let mainFile = tempDir.appendingPathComponent("wubi86_jidian.dict.yaml")
        try "---\nname: main\n...\n工\taaaa".write(to: mainFile, atomically: true, encoding: .utf8)

        // 缺少 `...` 的无效码表（应被跳过）
        let brokenFile = tempDir.appendingPathComponent("broken.dict.yaml")
        try "name: broken\n无头部\taaaa".write(to: brokenFile, atomically: true, encoding: .utf8)

        // 非码表 yaml（应被跳过）
        let schemaFile = tempDir.appendingPathComponent("wubi86_jidian.schema.yaml")
        try "schema:\n  name: test\n...".write(to: schemaFile, atomically: true, encoding: .utf8)

        let files = try RimeDirectory.scanDictFiles(in: tempDir)
        #expect(files.count == 2)
        // 用户词库应排在极点主表之前
        #expect(files[0].fileName == "wubi86_jidian_user.dict.yaml")
        #expect(files[0].displayName == "用户词库")
        #expect(files[1].fileName == "wubi86_jidian.dict.yaml")
        #expect(files[1].displayName == "极点主表")
    }

    @Test("DictIndex 支持跨词库同码检索与已知词判定")
    func crossDictIndexLookup() throws {
        let d1 = try RimeDictParser.parse("---\n...\n工\taaaa\t100")
        let d2 = try RimeDictParser.parse("---\n...\n工业\taaaa\t200\n开发\tgant")

        let info1 = DictFileInfo(url: URL(fileURLWithPath: "/tmp/a.dict.yaml"), fileName: "a.dict.yaml", displayName: "主表")
        let info2 = DictFileInfo(url: URL(fileURLWithPath: "/tmp/b.dict.yaml"), fileName: "b.dict.yaml", displayName: "用户词库")

        let index = DictIndex(dicts: [(info1, d1), (info2, d2)])

        #expect(index.containsWord("开发"))
        #expect(!index.containsWord("未收录词"))

        let matches = index.matches(forCode: "aaaa")
        #expect(matches.count == 2)
        #expect(Set(matches.map(\.word)) == ["工", "工业"])
    }

    @Test("SquirrelDeployer 异步执行成功与可执行文件缺失报错")
    func deployerExecution() async throws {
        // 使用 /usr/bin/true 模拟成功退出
        let result = try await SquirrelDeployer.deploy(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            arguments: []
        )
        #expect(result.exitCode == 0)

        // 不存在的可执行文件应抛出 squirrelNotFound
        let missingURL = URL(fileURLWithPath: "/tmp/nonexistent-squirrel-binary")
        await #expect(throws: RimePulseError.squirrelNotFound(path: missingURL.path)) {
            _ = try await SquirrelDeployer.deploy(executableURL: missingURL)
        }
    }

    @Test("RimeLuaInstaller：支持方案扫描、幂等安装与无损卸载")
    func luaInstallerInstallAndUninstall() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RimeLuaTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 模拟一个方案与已有用户自定义配置
        let schemaURL = tempDir.appendingPathComponent("wubi86_jidian.schema.yaml")
        try "schema:\n  schema_id: wubi86_jidian\n  name: \"极点五笔86\"\n".write(
            to: schemaURL,
            atomically: true,
            encoding: .utf8
        )
        let customURL = tempDir.appendingPathComponent("wubi86_jidian.custom.yaml")
        let originalCustom = "patch:\n  menu/page_size: 7\n"
        try originalCustom.write(to: customURL, atomically: true, encoding: .utf8)

        // 安装前应识别出方案且未安装
        let before = RimeLuaInstaller.scanSchemas(in: tempDir)
        #expect(before.count == 1)
        #expect(before[0].displayName == "极点五笔86")
        #expect(!before[0].isLuaLoggerInstalled)

        // 连续安装两次应幂等，不破坏原有配置
        try RimeLuaInstaller.install(schemaID: "wubi86_jidian", in: tempDir, logFilePath: "/tmp/test.log")
        try RimeLuaInstaller.install(schemaID: "wubi86_jidian", in: tempDir, logFilePath: "/tmp/test.log")

        let afterInstall = RimeLuaInstaller.scanSchemas(in: tempDir)
        #expect(afterInstall[0].isLuaLoggerInstalled)

        let patchedText = try String(contentsOf: customURL, encoding: .utf8)
        #expect(patchedText.contains("menu/page_size: 7"))
        #expect(patchedText.components(separatedBy: "rimepulse_logger").count == 2) // 仅出现 1 次

        // 卸载后原有 custom.yaml 内容应完全无损恢复，lua 文件同步清理
        try RimeLuaInstaller.uninstall(schemaID: "wubi86_jidian", in: tempDir)
        let afterUninstall = RimeLuaInstaller.scanSchemas(in: tempDir)
        #expect(!afterUninstall[0].isLuaLoggerInstalled)
        let restoredText = try String(contentsOf: customURL, encoding: .utf8)
        #expect(restoredText == originalCustom)
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("lua/rimepulse_logger.lua").path))
    }

    @Test("DictIndex：支持反查词条所在词库与分组归属")
    func dictIndexWordLocations() throws {
        let grouped = try RimeDictParser.parse("""
        ---
        dict_grouped: true
        ...
        ## 开发术语
        鼠须管\tvedt
        """)
        let normal = try RimeDictParser.parse("""
        ---
        name: english
        ...
        SwiftUI\tswiftui
        """)
        let info1 = DictFileInfo(
            url: URL(fileURLWithPath: "/tmp/user.dict.yaml"),
            fileName: "user.dict.yaml",
            displayName: "用户词库",
            fileSize: 0,
            modifiedAt: nil
        )
        let info2 = DictFileInfo(
            url: URL(fileURLWithPath: "/tmp/en.dict.yaml"),
            fileName: "en.dict.yaml",
            displayName: "英文词库",
            fileSize: 0,
            modifiedAt: nil
        )

        let index = DictIndex(dicts: [(info1, grouped), (info2, normal)])
        let loc1 = index.locations(forWord: "鼠须管")
        #expect(loc1.count == 1)
        #expect(loc1[0].displayLabel == "用户词库 · 开发术语")

        let loc2 = index.locations(forWord: "SwiftUI")
        #expect(loc2.count == 1)
        #expect(loc2[0].displayLabel == "英文词库")

        #expect(index.locations(forWord: "未收录词").isEmpty)

        // 验证词库结构与分组词条摘要统计
        let groupedSummary = index.summary(forFileName: "user.dict.yaml")
        #expect(groupedSummary?.isGrouped == true)
        #expect(groupedSummary?.totalWordCount == 1)
        #expect(groupedSummary?.groups.first?.name == "开发术语")
        #expect(groupedSummary?.groups.first?.wordCount == 1)

        let normalSummary = index.summary(forFileName: "en.dict.yaml")
        #expect(normalSummary?.isGrouped == false)
        #expect(normalSummary?.totalWordCount == 1)
    }
}
