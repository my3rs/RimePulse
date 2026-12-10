import AppKit
import Foundation
import Observation
import RimePulseCore

/// 主窗口右侧内容区路由目标
enum WorkspaceDestination: Equatable {
    /// 首页数据看板
    case dashboard
    /// 新词发现候选榜
    case candidates
    /// Rime 词库编辑器
    case dict
}

/// 主工作区状态容器：管理词库列表、当前打开的词库、分组选择、搜索过滤与保存部署
@MainActor
@Observable
final class DictWorkspaceStore {
    /// 目录中扫描到的所有 `.dict.yaml` 文件
    var dictFiles: [DictFileInfo] = []
    /// 当前选中的词库文件
    var selectedFile: DictFileInfo?
    /// 当前加载进内存的词库文档
    var currentDict: RimeDict?
    /// 分组模式下当前选中的分组 ID（nil 表示显示全部分组词条）
    var selectedGroupID: UInt64? {
        didSet {
            guard selectedGroupID != oldValue else { return }
            contextSwitchVersion &+= 1
            rebuildDisplayedWords()
        }
    }

    /// 当前搜索关键字
    var searchText: String = "" {
        didSet {
            guard searchText != oldValue else { return }
            rebuildDisplayedWords()
        }
    }

    /// 缓存后的当前展示词条列表（避免每次视图刷新重复 flatMap / filter）
    private(set) var displayedWords: [WordEntry] = []
    /// 展示列表版本号：仅在数据源真实变更时递增，供 NSTableView 精准 reloadData
    private(set) var wordsVersion: UInt64 = 0
    /// 视图上下文切换版本号：仅在切换词库或分组时递增，供表格滚回顶部并触发柔和过渡
    private(set) var contextSwitchVersion: UInt64 = 0
    /// 是否有未保存的修改
    var hasUnsavedChanges: Bool = false
    /// 是否正在展示添词 Popover（同时供工具栏 `+` 与 `⌘N` 快捷键控制）
    var isShowingAddPopover: Bool = false
    /// 主窗口当前展示的页面（默认落地到首页看板）
    var activeDestination: WorkspaceDestination = .dashboard

    /// 五笔与英文自动取码器（由参考码表后台构建）
    var encoder: WubiEncoder?
    /// 全词库同码与已知词内存索引（后台异步构建）
    private(set) var dictIndex: DictIndex?
    private(set) var isBuildingIndex: Bool = false

    /// 加载/保存/部署状态与提示
    var isLoading: Bool = false
    var isDeploying: Bool = false
    var statusMessage: String?
    var errorMessage: String?

    private let settings: AppSettings
    private var filterTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private var loadToken: UInt64 = 0
    private var hasBootstrapped: Bool = false

    init(settings: AppSettings) {
        self.settings = settings
        self.activeDestination = settings.dashboardStatsEnabled ? .dashboard : .dict
    }

    // MARK: - 派生视图数据

    /// 当前词库的分组列表（普通模式下为空）
    var currentGroups: [WordGroup] {
        guard case .grouped(let groups) = currentDict?.body else { return [] }
        return groups
    }

    /// 当前视图是否允许词条拖动排序（搜索过滤或分组模式的“全部分组”汇总视图下禁用）
    var canReorderWords: Bool {
        guard let currentDict else { return false }
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        switch currentDict.body {
        case .normal:
            return true
        case .grouped:
            return selectedGroupID != nil
        }
    }

    /// 重新构建缓存的展示词条列表（大数据量搜索自动转后台异步过滤）
    private func rebuildDisplayedWords() {
        filterTask?.cancel()
        guard let currentDict else {
            displayedWords = []
            wordsVersion &+= 1
            return
        }

        let baseWords: [WordEntry]
        switch currentDict.body {
        case .normal(let words):
            baseWords = words
        case .grouped(let groups):
            if let selectedGroupID,
               let group = groups.first(where: { $0.id == selectedGroupID }) {
                baseWords = group.words
            } else {
                baseWords = groups.flatMap(\.words)
            }
        }

        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            displayedWords = baseWords
            wordsVersion &+= 1
            return
        }

        // 小数据集同步过滤，大数据集转后台异步过滤，避免输入卡顿
        if baseWords.count <= 5000 {
            displayedWords = Self.filterWords(baseWords, keyword: keyword)
            wordsVersion &+= 1
        } else {
            filterTask = Task { [baseWords, keyword] in
                let filtered = await Task.detached(priority: .userInitiated) {
                    Self.filterWords(baseWords, keyword: keyword)
                }.value
                guard !Task.isCancelled else { return }
                self.displayedWords = filtered
                self.wordsVersion &+= 1
            }
        }
    }

    private nonisolated static func filterWords(_ words: [WordEntry], keyword: String) -> [WordEntry] {
        words.filter { entry in
            entry.word.localizedCaseInsensitiveContains(keyword)
                || entry.code.localizedCaseInsensitiveContains(keyword)
                || entry.note.localizedCaseInsensitiveContains(keyword)
        }
    }

    // MARK: - 加载与切换

    /// 幂等初始化词库目录与全库索引（避免主窗口与菜单栏重复触发冷启动扫描）
    func ensureLoaded() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        await refreshDirectory()
    }

    /// 扫描 Rime 目录并自动加载首个词库与参考码表
    func refreshDirectory() async {
        hasBootstrapped = true
        isLoading = true
        errorMessage = nil
        let directoryURL = settings.rimeDirectoryURL

        do {
            let customNames = settings.customDisplayNames
            let files = try await Task.detached(priority: .userInitiated) {
                try RimeDirectory.scanDictFiles(in: directoryURL, customDisplayNames: customNames)
            }.value

            dictFiles = files
            statusMessage = "已扫描到 \(files.count) 个词库"

            // 后台加载五笔参考码表与全词库同码索引（不阻塞主界面打开）
            Task { await loadReferenceEncoder(from: files) }
            rebuildDictIndex(from: files)

            if let current = selectedFile, files.contains(where: { $0.url == current.url }) {
                await selectFile(current)
            } else if let first = files.first {
                await selectFile(first)
            } else {
                selectedFile = nil
                currentDict = nil
                rebuildDisplayedWords()
            }
        } catch {
            errorMessage = error.localizedDescription
            dictFiles = []
            selectedFile = nil
            currentDict = nil
            rebuildDisplayedWords()
        }

        isLoading = false
    }

    /// 切换并解析指定词库文件（带防竞态令牌，快速连点只应用最后一次选择）
    func selectFile(_ file: DictFileInfo) async {
        loadToken &+= 1
        let currentToken = loadToken

        selectedFile = file
        isLoading = true
        errorMessage = nil

        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try RimeDictParser.load(from: file.url)
            }.value

            // 若期间用户又切换了其他词库，丢弃过期结果
            guard currentToken == loadToken else { return }

            currentDict = loaded
            hasUnsavedChanges = false
            if case .grouped(let groups) = loaded.body {
                selectedGroupID = groups.first?.id
            } else {
                selectedGroupID = nil
            }
            contextSwitchVersion &+= 1
            rebuildDisplayedWords()
            statusMessage = "已加载「\(file.displayName)」，共 \(loaded.totalWordCount) 条"
        } catch {
            guard currentToken == loadToken else { return }
            errorMessage = error.localizedDescription
            currentDict = nil
            rebuildDisplayedWords()
        }

        if currentToken == loadToken {
            isLoading = false
        }
    }

    /// 后台加载参考码表以构建五笔单字映射
    private func loadReferenceEncoder(from files: [DictFileInfo]) async {
        let targetName = settings.referenceDictFileName
        guard let refFile = files.first(where: { $0.fileName == targetName }) else {
            encoder = nil
            return
        }

        let built: WubiEncoder? = await Task.detached(priority: .utility) {
            guard let refDict = try? RimeDictParser.load(from: refFile.url) else {
                return nil
            }
            return WubiEncoder(referenceDict: refDict)
        }.value

        encoder = built
    }

    /// 后台扫描全部词库构建跨词库同码索引与已知词集合
    func rebuildDictIndex(from files: [DictFileInfo]? = nil) {
        let targetFiles = files ?? dictFiles
        indexTask?.cancel()
        guard !targetFiles.isEmpty else {
            dictIndex = nil
            isBuildingIndex = false
            return
        }

        isBuildingIndex = true
        indexTask = Task {
            let built: DictIndex = await Task.detached(priority: .utility) {
                var loaded: [(info: DictFileInfo, dict: RimeDict)] = []
                loaded.reserveCapacity(targetFiles.count)
                for info in targetFiles {
                    if Task.isCancelled { break }
                    if let dict = try? RimeDictParser.load(from: info.url) {
                        loaded.append((info, dict))
                    }
                }
                return DictIndex(dicts: loaded)
            }.value

            guard !Task.isCancelled else { return }
            self.dictIndex = built
            self.isBuildingIndex = false
        }
    }

    /// 实时查询全词库中与指定编码相同的词条（优先反映当前内存词库的未保存修改）
    func codeMatches(for code: String) -> [CodeMatch] {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let currentFileName = selectedFile?.fileName
        var results = (dictIndex?.matches(forCode: trimmed) ?? [])
            .filter { $0.dictFileName != currentFileName }

        if let currentDict, let selectedFile {
            let localMatches = currentDict.allWords
                .filter { $0.code == trimmed }
                .map { entry in
                    CodeMatch(
                        word: entry.word,
                        code: entry.code,
                        priority: entry.priority,
                        dictFileName: selectedFile.fileName,
                        dictDisplayName: selectedFile.displayName
                    )
                }
            results.insert(contentsOf: localMatches, at: 0)
        }

        // 按权重降序展示，方便用户一眼看出谁排在首选
        return results.sorted {
            (Int($0.priority) ?? 0) > (Int($1.priority) ?? 0)
        }
    }

    /// 判断某词条是否已被全词库任一词库收录
    func isWordAlreadyIndexed(_ word: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let currentDict, currentDict.allWords.contains(where: { $0.word == trimmed }) {
            return true
        }
        return dictIndex?.containsWord(trimmed) ?? false
    }

    /// 反查某词条在全词库中的归属位置（词库名与分组名，优先反映当前内存词库修改）
    func wordLocations(for word: String) -> [WordLocation] {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let currentFileName = selectedFile?.fileName
        var results = (dictIndex?.locations(forWord: trimmed) ?? [])
            .filter { $0.dictFileName != currentFileName }

        if let currentDict, let selectedFile {
            switch currentDict.body {
            case .normal(let entries):
                if entries.contains(where: { $0.word == trimmed }) {
                    let loc = WordLocation(
                        dictFileName: selectedFile.fileName,
                        dictDisplayName: selectedFile.displayName,
                        groupName: nil
                    )
                    results.insert(loc, at: 0)
                }
            case .grouped(let groups):
                var localLocs: [WordLocation] = []
                for group in groups where group.words.contains(where: { $0.word == trimmed }) {
                    localLocs.append(
                        WordLocation(
                            dictFileName: selectedFile.fileName,
                            dictDisplayName: selectedFile.displayName,
                            groupName: group.name
                        )
                    )
                }
                if !localLocs.isEmpty {
                    results.insert(contentsOf: localLocs, at: 0)
                }
            }
        }

        return results
    }

    /// 获取指定词库的词条规模与分组统计摘要（优先反映当前打开词库的未保存修改）
    func dictSummary(for file: DictFileInfo) -> DictSummary? {
        if selectedFile?.id == file.id, let currentDict {
            switch currentDict.body {
            case .normal(let entries):
                return DictSummary(
                    fileName: file.fileName,
                    totalWordCount: entries.count,
                    isGrouped: false,
                    groups: []
                )
            case .grouped(let groups):
                return DictSummary(
                    fileName: file.fileName,
                    totalWordCount: groups.reduce(0) { $0 + $1.words.count },
                    isGrouped: true,
                    groups: groups.map { DictSummary.GroupStat(name: $0.name, wordCount: $0.words.count) }
                )
            }
        }
        return dictIndex?.summary(forFileName: file.fileName)
    }

    /// 跳转到指定词库并可选定位到指定分组（供首页看板点击归属标签使用）
    func openDict(fileName: String, groupName: String?) async {
        guard let targetFile = dictFiles.first(where: { $0.fileName == fileName }) else { return }
        activeDestination = .dict
        if selectedFile?.id != targetFile.id {
            await selectFile(targetFile)
        }
        if let groupName,
           let matchedGroup = currentGroups.first(where: { $0.name == groupName }) {
            selectedGroupID = matchedGroup.id
        } else if groupName == nil && currentDict?.isGroupMode == true {
            selectedGroupID = nil
        }
    }

    // MARK: - 词条增删改与自动取码

    /// 根据输入词条自动生成建议编码（中文五笔 / 英文建议）
    func suggestCode(for word: String) -> String {
        if let encoder {
            return encoder.suggestCode(
                for: word,
                englishStrategy: settings.englishCodeStrategy
            ) ?? ""
        }
        // 尚未加载中文参考表时，纯英文仍可生成编码建议
        if WubiEncoder.isPureEnglishWord(word) {
            return WubiEncoder.encodeEnglish(word, strategy: settings.englishCodeStrategy) ?? ""
        }
        return ""
    }

    /// 按编码有序新增词条
    func addWord(word: String, code: String, priority: String = "", note: String = "") {
        guard var dict = currentDict else { return }
        let trimmedWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWord.isEmpty, !trimmedCode.isEmpty else { return }

        let entry = WordEntry(
            word: trimmedWord,
            code: trimmedCode,
            priority: priority.trimmingCharacters(in: .whitespacesAndNewlines),
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        dict.insertSorted(entry, intoGroupID: selectedGroupID)
        currentDict = dict
        hasUnsavedChanges = true
        rebuildDisplayedWords()
        statusMessage = "已添加「\(trimmedWord)」(\(trimmedCode))"
    }

    /// 更新已有词条
    func updateWord(_ entry: WordEntry) {
        guard var dict = currentDict else { return }
        if dict.updateWord(entry) {
            currentDict = dict
            hasUnsavedChanges = true
            rebuildDisplayedWords()
            statusMessage = "已更新「\(entry.word)」"
        }
    }

    /// 批量删除词条
    func deleteWords(ids: Set<UInt64>) {
        guard var dict = currentDict, !ids.isEmpty else { return }
        let removed = dict.deleteWords(ids: ids)
        if removed > 0 {
            currentDict = dict
            hasUnsavedChanges = true
            rebuildDisplayedWords()
            statusMessage = "已删除 \(removed) 条词条"
        }
    }

    /// 跨词库移动词条：有序写入目标词库并从当前词库移除
    func moveWords(ids: Set<UInt64>, to targetFile: DictFileInfo) async {
        guard var sourceDict = currentDict,
              !ids.isEmpty,
              targetFile.id != selectedFile?.id else {
            return
        }

        let movingEntries = sourceDict.allWords.filter { ids.contains($0.id) }
        guard !movingEntries.isEmpty else { return }

        errorMessage = nil
        do {
            try await Task.detached(priority: .userInitiated) {
                var targetDict = try RimeDictParser.load(from: targetFile.url)
                for entry in movingEntries {
                    // 分配新 ID 避免与目标表冲突
                    let copy = WordEntry(
                        word: entry.word,
                        code: entry.code,
                        priority: entry.priority,
                        note: entry.note
                    )
                    targetDict.insertSorted(copy)
                }
                try RimeDictParser.save(targetDict)
            }.value

            sourceDict.deleteWords(ids: ids)
            currentDict = sourceDict
            hasUnsavedChanges = true
            rebuildDisplayedWords()
            rebuildDictIndex()
            statusMessage = "已将 \(movingEntries.count) 条词条移动至「\(targetFile.displayName)」（当前词库待保存）"
        } catch {
            errorMessage = "移动失败：\(error.localizedDescription)"
        }
    }

    /// 按编码与权重排序当前词库（或当前分组）
    func sortCurrentWords() {
        guard var dict = currentDict else { return }
        dict.sortWords(inGroupID: selectedGroupID)
        currentDict = dict
        hasUnsavedChanges = true
        rebuildDisplayedWords()
        statusMessage = "已按编码重新排序"
    }

    /// 拖动调整当前视图的词条顺序
    func moveWords(fromOffsets: IndexSet, toOffset: Int) {
        guard canReorderWords, var dict = currentDict else { return }
        if dict.moveWords(fromOffsets: fromOffsets, toOffset: toOffset, inGroupID: selectedGroupID) {
            currentDict = dict
            hasUnsavedChanges = true
            rebuildDisplayedWords()
            statusMessage = "已调整词条顺序"
        }
    }

    // MARK: - 分组管理（新增、重命名、删除、合并、拖动排序）

    /// 新增空分组并自动选中该分组
    @discardableResult
    func addGroup(name: String) -> Bool {
        guard var dict = currentDict else { return false }
        guard let created = dict.addGroup(name: name) else { return false }
        currentDict = dict
        hasUnsavedChanges = true
        selectedGroupID = created.id
        rebuildDisplayedWords()
        statusMessage = "已新建分组「\(created.name)」"
        return true
    }

    /// 重命名分组
    func renameGroup(id: UInt64, to newName: String) {
        guard var dict = currentDict else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if dict.renameGroup(id: id, to: trimmed) {
            currentDict = dict
            hasUnsavedChanges = true
            statusMessage = "已将分组重命名为「\(trimmed)」"
        }
    }

    /// 删除分组及其内所有词条
    func deleteGroup(id: UInt64) {
        guard var dict = currentDict else { return }
        if let removed = dict.deleteGroup(id: id) {
            currentDict = dict
            hasUnsavedChanges = true
            if selectedGroupID == id {
                selectedGroupID = currentGroups.first?.id
            }
            rebuildDisplayedWords()
            statusMessage = "已删除分组「\(removed.name)」（含 \(removed.words.count) 条词条）"
        }
    }

    /// 将源分组合并到目标分组，并切换选中到目标分组
    func mergeGroup(sourceID: UInt64, into targetID: UInt64) {
        guard var dict = currentDict else { return }
        let sourceName = currentGroups.first(where: { $0.id == sourceID })?.name ?? ""
        let targetName = currentGroups.first(where: { $0.id == targetID })?.name ?? ""
        if let movedCount = dict.mergeGroup(sourceID: sourceID, into: targetID) {
            currentDict = dict
            hasUnsavedChanges = true
            selectedGroupID = targetID
            rebuildDisplayedWords()
            statusMessage = "已将「\(sourceName)」的 \(movedCount) 条词条合并至「\(targetName)」"
        }
    }

    /// 拖动调整分组顺序
    func moveGroups(fromOffsets: IndexSet, toOffset: Int) {
        guard var dict = currentDict else { return }
        if dict.moveGroups(fromOffsets: fromOffsets, toOffset: toOffset) {
            currentDict = dict
            hasUnsavedChanges = true
            if selectedGroupID == nil {
                rebuildDisplayedWords()
            }
            statusMessage = "已调整分组顺序"
        }
    }

    // MARK: - 保存与热部署

    /// 保存当前词库到磁盘，并根据偏好决定是否自动部署鼠须管
    func saveCurrentDict() async {
        guard let dict = currentDict else { return }
        errorMessage = nil

        do {
            try await Task.detached(priority: .userInitiated) {
                try RimeDictParser.save(dict)
            }.value

            hasUnsavedChanges = false
            statusMessage = "已保存「\(selectedFile?.displayName ?? dict.fileName)」"
            rebuildDictIndex()

            if settings.autoDeployOnSave {
                await deploySquirrel()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 触发鼠须管热部署（`Squirrel --reload`）
    func deploySquirrel() async {
        guard !isDeploying else { return }
        isDeploying = true
        errorMessage = nil

        do {
            let result = try await SquirrelDeployer.deploy()
            let elapsed = String(format: "%.2fs", result.duration)
            statusMessage = "鼠须管热部署完成（\(elapsed)）"
        } catch {
            errorMessage = error.localizedDescription
        }

        isDeploying = false
    }

    /// 在 Finder 中打开当前 Rime 配置目录
    func revealRimeDirectoryInFinder() {
        NSWorkspace.shared.open(settings.rimeDirectoryURL)
    }

    /// 在 Finder 中定位指定词库文件
    func revealDictInFinder(_ file: DictFileInfo) {
        NSWorkspace.shared.activateFileViewerSelecting([file.url])
    }

    /// 修改词库的侧边栏显示名称（仅改别名，不改磁盘文件名，避免破坏 Rime 引用）
    func renameDictDisplayName(for file: DictFileInfo, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        settings.customDisplayNames[file.fileName] = trimmed
        applyDisplayName(trimmed, toFileName: file.fileName)
        statusMessage = "已将「\(file.fileName)」显示为「\(trimmed)」"
    }

    /// 恢复词库的默认显示名称
    func resetDictDisplayName(for file: DictFileInfo) {
        settings.customDisplayNames.removeValue(forKey: file.fileName)
        let fallback = RimeDirectory.defaultDisplayNames[file.fileName]
            ?? String(file.fileName.dropLast(".dict.yaml".count))
        applyDisplayName(fallback, toFileName: file.fileName)
        statusMessage = "已恢复默认显示名称「\(fallback)」"
    }

    private func applyDisplayName(_ name: String, toFileName fileName: String) {
        dictFiles = dictFiles.map { item in
            guard item.fileName == fileName else { return item }
            return DictFileInfo(
                url: item.url,
                fileName: item.fileName,
                displayName: name,
                fileSize: item.fileSize,
                modifiedAt: item.modifiedAt
            )
        }
        if let selected = selectedFile, selected.fileName == fileName {
            selectedFile = dictFiles.first(where: { $0.fileName == fileName })
        }
    }
}
