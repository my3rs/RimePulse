import Foundation

/// 磁盘上的 `.dict.yaml` 码表元信息
public struct DictFileInfo: Identifiable, Equatable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let fileName: String
    public let displayName: String
    public let fileSize: Int64
    public let modifiedAt: Date?

    public init(
        url: URL,
        fileName: String,
        displayName: String,
        fileSize: Int64 = 0,
        modifiedAt: Date? = nil
    ) {
        self.url = url
        self.fileName = fileName
        self.displayName = displayName
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
    }
}

/// Rime 配置目录扫描与常用码表别名映射
public enum RimeDirectory {
    /// 默认 macOS 鼠须管用户配置目录：`~/Library/Rime`
    public static var defaultDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Rime", isDirectory: true)
    }

    /// 内置常用文件名显示映射
    public static let defaultDisplayNames: [String: String] = [
        "wubi86_jidian_user.dict.yaml": "用户词库",
        "wubi86_jidian.dict.yaml": "极点主表",
        "wubi86_jidian_extra.dict.yaml": "分类词库",
        "wubi86_jidian_english.dict.yaml": "英文词库",
        "pinyin_simp.dict.yaml": "拼音词库"
    ]

    /// 常用词库在侧边栏的优先排序权重（数值越小越靠前）
    private static let priorityOrder: [String: Int] = [
        "wubi86_jidian_user.dict.yaml": 0,
        "wubi86_jidian_extra.dict.yaml": 1,
        "wubi86_jidian_english.dict.yaml": 2,
        "wubi86_jidian.dict.yaml": 3,
        "pinyin_simp.dict.yaml": 4
    ]

    /// 扫描指定目录下所有包含有效 YAML 头部结束标记（`...`）的 `.dict.yaml` 文件
    public static func scanDictFiles(
        in directory: URL = defaultDirectoryURL,
        customDisplayNames: [String: String] = [:]
    ) throws -> [DictFileInfo] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            throw RimePulseError.rimeDirectoryNotFound(path: directory.path)
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let items = try fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )

        let mergedNames = defaultDisplayNames.merging(customDisplayNames) { _, custom in custom }
        var results: [DictFileInfo] = []

        for url in items {
            let fileName = url.lastPathComponent
            guard fileName.hasSuffix(".dict.yaml") else { continue }

            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            guard hasValidHeaderEnd(at: url) else { continue }

            let displayName = mergedNames[fileName]
                ?? String(fileName.dropLast(".dict.yaml".count))

            results.append(
                DictFileInfo(
                    url: url,
                    fileName: fileName,
                    displayName: displayName,
                    fileSize: Int64(values?.fileSize ?? 0),
                    modifiedAt: values?.contentModificationDate
                )
            )
        }

        return results.sorted { lhs, rhs in
            let p1 = priorityOrder[lhs.fileName] ?? Int.max
            let p2 = priorityOrder[rhs.fileName] ?? Int.max
            if p1 != p2 { return p1 < p2 }
            return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
        }
    }

    /// 仅读取文件前 8KB 检查是否存在独立的 `...` 行，避免扫描阶段加载整张大码表
    private static func hasValidHeaderEnd(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }

        guard let data = try? handle.read(upToCount: 8192),
              let prefix = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return false
        }

        let normalized = prefix
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        return normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .contains { $0.trimmingCharacters(in: .whitespaces) == "..." }
    }
}
