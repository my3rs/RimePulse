import Foundation

/// 码表正文内容：用枚举绑定模式与数据，避免非法状态
public enum RimeDictBody: Equatable, Sendable {
    /// 普通模式：平铺词条列表
    case normal([WordEntry])
    /// 分组模式（头部包含 `dict_grouped: true`）：按 `## 分组名` 组织
    case grouped([WordGroup])
}

/// Rime `.dict.yaml` 码表文档模型
public struct RimeDict: Equatable, Sendable {
    /// 磁盘文件路径（内存新建时可为 nil）
    public var fileURL: URL?
    /// 原始 YAML 头部（含结束标记 `...`），写回时原样保留
    public var header: String
    /// 码表正文（普通模式或分组模式）
    public var body: RimeDictBody

    public init(fileURL: URL? = nil, header: String, body: RimeDictBody) {
        self.fileURL = fileURL
        self.header = header
        self.body = body
    }

    /// 是否为分组模式
    public var isGroupMode: Bool {
        if case .grouped = body { return true }
        return false
    }

    /// 文件名（如 `wubi86_jidian_user.dict.yaml`）
    public var fileName: String {
        fileURL?.lastPathComponent ?? "未命名词库.dict.yaml"
    }

    /// 词库总词条数
    public var totalWordCount: Int {
        switch body {
        case .normal(let words):
            return words.count
        case .grouped(let groups):
            return groups.reduce(0) { $0 + $1.words.count }
        }
    }

    /// 展平获取全部词条（常用于检索、构建索引）
    public var allWords: [WordEntry] {
        switch body {
        case .normal(let words):
            return words
        case .grouped(let groups):
            return groups.flatMap(\.words)
        }
    }
}
