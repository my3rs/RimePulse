import SwiftUI
import RimePulseCore

/// 单表查重面板：按词条聚合展示重复项，支持逐条删除或一键保留每组权重最高项
struct DuplicateWordsSheet: View {
    @Environment(DictWorkspaceStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var includeSingleChar: Bool = false

    private var duplicateGroups: [(word: String, entries: [WordEntry])] {
        guard let dict = store.currentDict else { return [] }
        return dict
            .findDuplicateWords(includeSingleChar: includeSingleChar)
            .map { (word: $0.key, entries: $0.value) }
            .sorted { $0.word.localizedStandardCompare($1.word) == .orderedAscending }
    }

    var body: some View {
        let groups = duplicateGroups

        VStack(spacing: 0) {
            // 顶部标题与筛选开关
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("单表查重")
                        .font(.headline)
                    Text(
                        groups.isEmpty
                            ? "未发现重复词条"
                            : "共 \(groups.count) 组重复词条"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("包含单字", isOn: $includeSingleChar)
                    .toggleStyle(.checkbox)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            // 中间内容区占满剩余高度，避免上下留白
            Group {
                if groups.isEmpty {
                    ContentUnavailableView(
                        "无重复词条",
                        systemImage: "checkmark.seal",
                        description: Text("当前词库没有重复收录的词条。")
                    )
                } else {
                    List {
                        ForEach(groups, id: \.word) { group in
                            Section {
                                ForEach(group.entries) { entry in
                                    HStack(spacing: 10) {
                                        Text(entry.code)
                                            .font(.system(.body, design: .monospaced))
                                            .frame(minWidth: 80, alignment: .leading)

                                        if !entry.priority.isEmpty {
                                            Text("权重 \(entry.priority)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }

                                        if !entry.note.isEmpty {
                                            Text(entry.note)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer()

                                        Button("删除", role: .destructive) {
                                            store.deleteWords(ids: [entry.id])
                                        }
                                        .buttonStyle(.borderless)
                                        .font(.caption)
                                    }
                                }
                            } header: {
                                HStack {
                                    Text(group.word)
                                        .font(.callout)
                                        .fontWeight(.semibold)
                                    Text("（\(group.entries.count) 条）")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // 底部操作栏
            HStack {
                if !groups.isEmpty {
                    Button("一键去重（保留最高权重）", role: .destructive) {
                        deduplicateAll(groups: groups)
                    }
                }

                Spacer()

                Button("完成") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 520, height: 420)
    }

    /// 每组按权重降序保留第 1 条，其余批量删除
    private func deduplicateAll(groups: [(word: String, entries: [WordEntry])]) {
        var idsToDelete = Set<UInt64>()
        for group in groups {
            let sorted = group.entries.sorted { $0.priorityValue > $1.priorityValue }
            for extra in sorted.dropFirst() {
                idsToDelete.insert(extra.id)
            }
        }
        store.deleteWords(ids: idsToDelete)
    }
}
