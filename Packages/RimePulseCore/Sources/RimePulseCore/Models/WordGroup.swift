import Foundation

/// 分组模式下的词条分组（对应 `## 组名`）
public struct WordGroup: Identifiable, Equatable, Hashable, Sendable {
    public let id: UInt64
    /// 分组名称
    public var name: String
    /// 分组内的词条列表
    public var words: [WordEntry]

    public init(
        id: UInt64 = WordIDGenerator.next(),
        name: String,
        words: [WordEntry] = []
    ) {
        self.id = id
        self.name = name
        self.words = words
    }
}
