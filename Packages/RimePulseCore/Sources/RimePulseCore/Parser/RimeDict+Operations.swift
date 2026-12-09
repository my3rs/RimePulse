import Foundation

/// 词条排序、有序插入、增删改与单表查重操作
public extension RimeDict {
    /// 词条排序比较规则：按 `code` 字典序升序，同码按权重数值降序
    static func shouldOrderBefore(_ lhs: WordEntry, _ rhs: WordEntry) -> Bool {
        if lhs.code != rhs.code {
            return lhs.code < rhs.code
        }
        return lhs.priorityValue > rhs.priorityValue
    }

    /// 按编码有序插入新词条
    /// - Parameters:
    ///   - entry: 待插入的词条
    ///   - groupID: 分组模式下的目标分组 ID（若为 nil，默认插入到最后一个分组；若尚无分组则创建「未命名」分组）
    /// - Returns: 实际插入的索引位置
    @discardableResult
    mutating func insertSorted(_ entry: WordEntry, intoGroupID groupID: UInt64? = nil) -> Int {
        switch body {
        case .normal(var words):
            let index = Self.insertionIndex(for: entry, in: words)
            words.insert(entry, at: index)
            body = .normal(words)
            return index

        case .grouped(var groups):
            if groups.isEmpty {
                groups.append(WordGroup(name: "未命名", words: [entry]))
                body = .grouped(groups)
                return 0
            }

            let targetGroupIndex: Int
            if let groupID, let found = groups.firstIndex(where: { $0.id == groupID }) {
                targetGroupIndex = found
            } else {
                targetGroupIndex = groups.count - 1
            }

            let index = Self.insertionIndex(for: entry, in: groups[targetGroupIndex].words)
            groups[targetGroupIndex].words.insert(entry, at: index)
            body = .grouped(groups)
            return index
        }
    }

    /// 按分组名称有序插入新词条（若分组模式中尚不存在该分组名，则自动新建该分组）
    @discardableResult
    mutating func insertSorted(_ entry: WordEntry, intoGroupName groupName: String?) -> Int {
        guard case .grouped(var groups) = body,
              let rawName = groupName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawName.isEmpty else {
            return insertSorted(entry, intoGroupID: nil)
        }

        if let existingIdx = groups.firstIndex(where: { $0.name == rawName }) {
            let index = Self.insertionIndex(for: entry, in: groups[existingIdx].words)
            groups[existingIdx].words.insert(entry, at: index)
            body = .grouped(groups)
            return index
        } else {
            groups.append(WordGroup(name: rawName, words: [entry]))
            body = .grouped(groups)
            return 0
        }
    }

    /// 更新已有词条（按 `entry.id` 定位）
    @discardableResult
    mutating func updateWord(_ updated: WordEntry) -> Bool {
        switch body {
        case .normal(var words):
            guard let idx = words.firstIndex(where: { $0.id == updated.id }) else { return false }
            words[idx] = updated
            body = .normal(words)
            return true

        case .grouped(var groups):
            for gIdx in groups.indices {
                if let wIdx = groups[gIdx].words.firstIndex(where: { $0.id == updated.id }) {
                    groups[gIdx].words[wIdx] = updated
                    body = .grouped(groups)
                    return true
                }
            }
            return false
        }
    }

    /// 批量删除指定 ID 的词条
    @discardableResult
    mutating func deleteWords(ids: Set<UInt64>) -> Int {
        guard !ids.isEmpty else { return 0 }
        var removedCount = 0

        switch body {
        case .normal(var words):
            let before = words.count
            words.removeAll { ids.contains($0.id) }
            removedCount = before - words.count
            body = .normal(words)

        case .grouped(var groups):
            for gIdx in groups.indices {
                let before = groups[gIdx].words.count
                groups[gIdx].words.removeAll { ids.contains($0.id) }
                removedCount += before - groups[gIdx].words.count
            }
            body = .grouped(groups)
        }
        return removedCount
    }

    /// 对普通模式全部词条或分组模式指定分组（nil 表示全部分组）按编码与权重排序
    mutating func sortWords(inGroupID groupID: UInt64? = nil) {
        switch body {
        case .normal(var words):
            words.sort(by: Self.shouldOrderBefore)
            body = .normal(words)

        case .grouped(var groups):
            for gIdx in groups.indices {
                if groupID == nil || groups[gIdx].id == groupID {
                    groups[gIdx].words.sort(by: Self.shouldOrderBefore)
                }
            }
            body = .grouped(groups)
        }
    }

    /// 单表查重：返回出现次数 >= 2 的词条分组（按 `word` 聚合）
    func findDuplicateWords(includeSingleChar: Bool = false) -> [String: [WordEntry]] {
        var buckets: [String: [WordEntry]] = [:]
        for entry in allWords {
            if !includeSingleChar && entry.word.count <= 1 { continue }
            buckets[entry.word, default: []].append(entry)
        }
        return buckets.filter { $0.value.count >= 2 }
    }

    // MARK: - 分组管理（新增、重命名、删除、合并、拖动排序）

    /// 新增空分组（仅分组模式有效；禁止空名或与已有分组重名）
    @discardableResult
    mutating func addGroup(name: String) -> WordGroup? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              case .grouped(var groups) = body,
              !groups.contains(where: { $0.name == trimmed }) else {
            return nil
        }
        let newGroup = WordGroup(name: trimmed, words: [])
        groups.append(newGroup)
        body = .grouped(groups)
        return newGroup
    }

    /// 重命名指定分组
    @discardableResult
    mutating func renameGroup(id: UInt64, to newName: String) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              case .grouped(var groups) = body,
              let idx = groups.firstIndex(where: { $0.id == id }) else {
            return false
        }
        groups[idx].name = trimmed
        body = .grouped(groups)
        return true
    }

    /// 删除指定分组及其内所有词条，返回被删除的分组（用于提示或撤销）
    @discardableResult
    mutating func deleteGroup(id: UInt64) -> WordGroup? {
        guard case .grouped(var groups) = body,
              let idx = groups.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let removed = groups.remove(at: idx)
        body = .grouped(groups)
        return removed
    }

    /// 将源分组的词条追加合并到目标分组，并删除源分组
    @discardableResult
    mutating func mergeGroup(sourceID: UInt64, into targetID: UInt64) -> Int? {
        guard sourceID != targetID,
              case .grouped(var groups) = body,
              let sourceIdx = groups.firstIndex(where: { $0.id == sourceID }),
              let targetIdx = groups.firstIndex(where: { $0.id == targetID }) else {
            return nil
        }

        let movedWords = groups[sourceIdx].words
        groups[targetIdx].words.append(contentsOf: movedWords)
        groups.remove(at: sourceIdx)
        body = .grouped(groups)
        return movedWords.count
    }

    /// 拖动调整分组顺序
    @discardableResult
    mutating func moveGroups(fromOffsets: IndexSet, toOffset: Int) -> Bool {
        guard case .grouped(var groups) = body else { return false }
        let moved = Self.moveElements(&groups, fromOffsets: fromOffsets, toOffset: toOffset)
        if moved {
            body = .grouped(groups)
        }
        return moved
    }

    // MARK: - 词条拖动排序

    /// 拖动调整普通模式或指定分组内的词条顺序（支持单行与多选多行）
    @discardableResult
    mutating func moveWords(
        fromOffsets: IndexSet,
        toOffset: Int,
        inGroupID groupID: UInt64? = nil
    ) -> Bool {
        switch body {
        case .normal(var words):
            let moved = Self.moveElements(&words, fromOffsets: fromOffsets, toOffset: toOffset)
            if moved { body = .normal(words) }
            return moved

        case .grouped(var groups):
            guard let groupID,
                  let gIdx = groups.firstIndex(where: { $0.id == groupID }) else {
                return false
            }
            let moved = Self.moveElements(&groups[gIdx].words, fromOffsets: fromOffsets, toOffset: toOffset)
            if moved { body = .grouped(groups) }
            return moved
        }
    }

    /// 通用数组元素多行重排（与 SwiftUI `.onMove` 及 `NSTableView` 拖拽缝隙索引语义一致）
    private static func moveElements<T>(
        _ array: inout [T],
        fromOffsets: IndexSet,
        toOffset: Int
    ) -> Bool {
        let validOffsets = fromOffsets.filter { $0 >= 0 && $0 < array.count }
        guard !validOffsets.isEmpty else { return false }

        let clampedDestination = max(0, min(toOffset, array.count))
        let movingItems = validOffsets.map { array[$0] }
        let removedBeforeDestination = validOffsets.filter { $0 < clampedDestination }.count

        for index in validOffsets.reversed() {
            array.remove(at: index)
        }
        let insertIndex = max(0, min(clampedDestination - removedBeforeDestination, array.count))
        array.insert(contentsOf: movingItems, at: insertIndex)
        return true
    }

    /// 寻找有序插入位置：首个排在新词条之后的元素位置
    private static func insertionIndex(for entry: WordEntry, in words: [WordEntry]) -> Int {
        // 寻找首个满足 `entry` 应排在其前面的位置
        if let idx = words.firstIndex(where: { shouldOrderBefore(entry, $0) }) {
            return idx
        }
        return words.count
    }
}
