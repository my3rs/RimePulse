import SwiftUI
import RimePulseCore

/// 原生 Popover 添词面板：支持五笔/英文自动取码、实时全词库同码预览与回车连续添加
struct AddWordPopoverView: View {
    @Environment(DictWorkspaceStore.self) private var store

    @State private var word: String = ""
    @State private var code: String = ""
    @State private var priority: String = ""
    @State private var note: String = ""
    @State private var lastAddedSummary: String?
    @FocusState private var isWordFieldFocused: Bool

    var body: some View {
        let trimmedWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = store.codeMatches(for: code)
        let alreadyExists = !trimmedWord.isEmpty && store.isWordAlreadyIndexed(trimmedWord)

        VStack(alignment: .leading, spacing: 12) {
            // 顶部标题与目标位置提示
            HStack {
                Text("添加词条")
                    .font(.headline)
                Spacer()
                if let targetLabel = targetDestinationLabel {
                    Text(targetLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // 主输入区：词条 + 编码
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text("词条")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                    TextField("输入词条", text: $word)
                        .textFieldStyle(.roundedBorder)
                        .focused($isWordFieldFocused)
                        .onChange(of: word) { _, newValue in
                            code = store.suggestCode(for: newValue)
                        }
                        .onSubmit { submit() }
                }

                HStack(spacing: 8) {
                    Text("编码")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                    TextField("自动生成或手动填写", text: $code)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit { submit() }
                }
            }

            // 辅助字段：权重 + 备注（紧凑并排）
            HStack(spacing: 8) {
                Text("权重")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
                TextField("可选", text: $priority)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 72)
                    .onSubmit { submit() }

                Text("备注")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("可选", text: $note)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { submit() }
            }

            // 已收录提醒
            if alreadyExists {
                Label("「\(trimmedWord)」已在现有词库中收录", systemImage: "info.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            // 实时全词库同码预览区
            if !code.trimmingCharacters(in: .whitespaces).isEmpty {
                sameCodePreviewSection(matches: matches)
            }

            Divider()

            // 底部状态与提交按钮
            HStack {
                if let summary = lastAddedSummary {
                    Label(summary, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .lineLimit(1)
                } else {
                    Text("回车连续添加 · Esc 关闭")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("添加") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!canSubmit)
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear {
            isWordFieldFocused = true
        }
    }

    @ViewBuilder
    private func sameCodePreviewSection(matches: [CodeMatch]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(matches.isEmpty ? "全词库无重码" : "全词库同码预览（\(matches.count)）")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(matches.isEmpty ? Color.green : Color.secondary)
                Spacer()
                if store.isBuildingIndex {
                    ProgressView()
                        .controlSize(.mini)
                }
            }

            if !matches.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(matches.prefix(12)) { match in
                            HStack(spacing: 6) {
                                Text(match.word)
                                    .font(.callout)
                                    .lineLimit(1)
                                Spacer()
                                Text(match.dictDisplayName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.quaternary, in: Capsule())
                                if !match.priority.isEmpty {
                                    Text(match.priority)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 32, alignment: .trailing)
                                }
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 112)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var canSubmit: Bool {
        store.currentDict != nil
            && !word.trimmingCharacters(in: .whitespaces).isEmpty
            && !code.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var targetDestinationLabel: String? {
        guard let fileName = store.selectedFile?.displayName else { return nil }
        if let groupID = store.selectedGroupID,
           let group = store.currentGroups.first(where: { $0.id == groupID }) {
            return "\(fileName) · \(group.name)"
        }
        return fileName
    }

    private func submit() {
        let trimmedWord = word.trimmingCharacters(in: .whitespaces)
        let trimmedCode = code.trimmingCharacters(in: .whitespaces)
        guard !trimmedWord.isEmpty, !trimmedCode.isEmpty else { return }

        store.addWord(word: trimmedWord, code: trimmedCode, priority: priority, note: note)
        lastAddedSummary = "已添加「\(trimmedWord)」"

        // 清空并保持焦点，方便连续录入下一条
        word = ""
        code = ""
        priority = ""
        note = ""
        isWordFieldFocused = true
    }
}
