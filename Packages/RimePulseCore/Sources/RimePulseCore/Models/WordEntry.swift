import Foundation
import os

/// 轻量级递增 ID 生成器，避免大词库加载时频繁创建 UUID
public enum WordIDGenerator {
    private static let lock = OSAllocatedUnfairLock<UInt64>(initialState: 1)

    /// 生成单个唯一 ID
    public static func next() -> UInt64 {
        lock.withLock { state in
            let id = state
            state += 1
            return id
        }
    }

    /// 一次性预留一段连续 ID，适合大词库批量解析
    public static func reserve(count: Int) -> UInt64 {
        guard count > 0 else { return next() }
        return lock.withLock { state in
            let start = state
            state += UInt64(count)
            return start
        }
    }
}

/// Rime 码表单条词条
/// 对应 `.dict.yaml` 中的一行：`词条\t编码[\t权重[\t备注]]`
public struct WordEntry: Identifiable, Equatable, Hashable, Sendable {
    public let id: UInt64
    /// 词条文本（第 0 列）
    public var word: String
    /// 输入编码（第 1 列）
    public var code: String
    /// 可选权重（第 2 列，保留原始字符串以保证无损回写）
    public var priority: String
    /// 可选备注（第 3 列）
    public var note: String

    public init(
        id: UInt64 = WordIDGenerator.next(),
        word: String,
        code: String,
        priority: String = "",
        note: String = ""
    ) {
        self.id = id
        self.word = word
        self.code = code
        self.priority = priority
        self.note = note
    }

    /// 用于同码排序比较的数值权重，空值或非数字按 0 处理
    public var priorityValue: Int {
        Int(priority.trimmingCharacters(in: .whitespaces)) ?? 0
    }

    /// 严格按 Rime 码表 4 种格式规则序列化为单行文本
    public func serializedLine() -> String {
        let hasPriority = !priority.isEmpty
        let hasNote = !note.isEmpty

        switch (hasPriority, hasNote) {
        case (true, true):
            return "\(word)\t\(code)\t\(priority)\t\(note)"
        case (true, false):
            return "\(word)\t\(code)\t\(priority)"
        case (false, true):
            // 无权重但有备注时必须保留第 2 列空位，确保备注仍在第 3 列
            return "\(word)\t\(code)\t\t\(note)"
        case (false, false):
            return "\(word)\t\(code)"
        }
    }

    /// 判断两条词条在内容上是否相同（忽略内存 ID）
    public func hasSameContent(as other: WordEntry) -> Bool {
        word == other.word
            && code == other.code
            && priority == other.priority
            && note == other.note
    }
}
