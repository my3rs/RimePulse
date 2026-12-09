import Foundation

/// Rime `.dict.yaml` 码表解析与无损序列化器
public enum RimeDictParser {
    /// 从磁盘文件加载并解析码表
    public static func load(from url: URL) throws -> RimeDict {
        let content: String
        do {
            content = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw RimePulseError.fileReadFailed(
                path: url.path,
                reason: error.localizedDescription
            )
        }
        return try parse(content, fileURL: url)
    }

    /// 将码表无损序列化并原子写入磁盘
    public static func save(_ dict: RimeDict, to url: URL? = nil) throws {
        guard let targetURL = url ?? dict.fileURL else {
            throw RimePulseError.fileWriteFailed(path: "", reason: "未指定保存路径。")
        }
        let text = serialize(dict)
        do {
            try text.write(to: targetURL, atomically: true, encoding: .utf8)
        } catch {
            throw RimePulseError.fileWriteFailed(
                path: targetURL.path,
                reason: error.localizedDescription
            )
        }
    }

    /// 解析 `.dict.yaml` 原始文本
    public static func parse(_ rawText: String, fileURL: URL? = nil) throws -> RimeDict {
        // 统一将 \r\n 和孤立 \r 规范化为 \n，保证跨平台换行一致
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        // 查找首个独立的 `...` 行作为 YAML 头部结束标记，避免注释中偶发 `...` 导致误切
        guard let headerEndLineIndex = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == "..."
        }) else {
            throw RimePulseError.missingHeaderEnd(fileName: fileURL?.lastPathComponent)
        }

        let headerLines = lines[...headerEndLineIndex]
        let header = headerLines.joined(separator: "\n")
        let bodyLines = lines.dropFirst(headerEndLineIndex + 1)

        let isGroupMode = detectGroupMode(in: headerLines)
        // 按正文行数一次性预留连续 ID，大词库（如 10 万行）仅加锁一次
        var nextID = WordIDGenerator.reserve(count: bodyLines.count + 16)

        if isGroupMode {
            let groups = parseGroups(bodyLines, nextID: &nextID)
            return RimeDict(fileURL: fileURL, header: header, body: .grouped(groups))
        } else {
            let words = parseNormalWords(bodyLines, nextID: &nextID)
            return RimeDict(fileURL: fileURL, header: header, body: .normal(words))
        }
    }

    /// 将码表模型无损序列化为 `.dict.yaml` 文本
    public static func serialize(_ dict: RimeDict) -> String {
        let bodyText: String
        switch dict.body {
        case .normal(let words):
            bodyText = words
                .map { $0.serializedLine() }
                .joined(separator: "\n")
        case .grouped(let groups):
            bodyText = groups
                .map { group -> String in
                    let title = "## \(group.name)"
                    guard !group.words.isEmpty else { return title }
                    let wordLines = group.words
                        .map { $0.serializedLine() }
                        .joined(separator: "\n")
                    return "\(title)\n\(wordLines)"
                }
                .joined(separator: "\n\n")
        }

        return "\(dict.header)\n\(bodyText)"
    }

    // MARK: - 内部解析辅助方法

    /// 判断 YAML 头部是否启用了分组模式（`dict_grouped: true`），忽略 `#` 注释行
    private static func detectGroupMode(in headerLines: ArraySlice<Substring>) -> Bool {
        for line in headerLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") { continue }
            // 移除行尾注释后再判定
            let withoutComment = trimmed.split(separator: "#", maxSplits: 1).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? trimmed
            if withoutComment == "dict_grouped: true" {
                return true
            }
        }
        return false
    }

    /// 解析普通模式下的所有词条行
    private static func parseNormalWords(
        _ lines: ArraySlice<Substring>,
        nextID: inout UInt64
    ) -> [WordEntry] {
        var result: [WordEntry] = []
        result.reserveCapacity(lines.count)

        for line in lines {
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let entry = parseWordLine(line, id: nextID) {
                nextID += 1
                result.append(entry)
            }
        }
        return result
    }

    /// 解析分组模式下的所有分组及词条
    private static func parseGroups(
        _ lines: ArraySlice<Substring>,
        nextID: inout UInt64
    ) -> [WordGroup] {
        var groups: [WordGroup] = []
        var currentGroupName: String?
        var currentWords: [WordEntry] = []

        func flushCurrentGroupIfNeeded() {
            if let name = currentGroupName {
                groups.append(WordGroup(id: nextID, name: name, words: currentWords))
                nextID += 1
                currentGroupName = nil
                currentWords = []
            } else if !currentWords.isEmpty {
                // 未命名词条块归入“未命名”组
                groups.append(WordGroup(id: nextID, name: "未命名", words: currentWords))
                nextID += 1
                currentWords = []
            }
        }

        for line in lines {
            if line.hasPrefix("## ") {
                flushCurrentGroupIfNeeded()
                let name = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                currentGroupName = name.isEmpty ? "未命名" : name
            } else if line.hasPrefix("#") {
                // 单 `#` 注释行忽略
                continue
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                // 空行作为分组边界
                flushCurrentGroupIfNeeded()
            } else if let entry = parseWordLine(line, id: nextID) {
                nextID += 1
                currentWords.append(entry)
            }
        }

        flushCurrentGroupIfNeeded()
        return groups
    }

    /// 解析单行词条：`词条\t编码[\t权重[\t备注]]`
    private static func parseWordLine(_ line: Substring, id: UInt64) -> WordEntry? {
        // 必须保留空子序列，避免 `词\t编码\t\t备注` 丢失第 2 列空位
        let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard columns.count >= 2 else { return nil }

        let word = String(columns[0])
        let code = String(columns[1])
        guard !word.isEmpty, !code.isEmpty else { return nil }

        let priority = columns.count >= 3 ? String(columns[2]) : ""
        let note: String
        if columns.count == 4 {
            note = String(columns[3])
        } else if columns.count > 4 {
            // 若备注中罕见包含 Tab，完整拼回以保证无损
            note = columns[3...].joined(separator: "\t")
        } else {
            note = ""
        }

        return WordEntry(
            id: id,
            word: word,
            code: code,
            priority: priority,
            note: note
        )
    }
}
