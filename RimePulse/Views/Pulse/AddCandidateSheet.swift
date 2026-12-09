import RimePulseCore
import SwiftUI

/// 新词加入词库确认弹窗：支持选择目标词库、目标分组（含 AI 推荐预选与新建分组）、微调编码与实时同码预览
struct AddCandidateSheet: View {
    @Environment(DictWorkspaceStore.self) private var workspaceStore
    @Environment(PulseStore.self) private var pulseStore
    @Environment(\.dismiss) private var dismiss

    let candidate: CandidateWord

    private static let createNewGroupTag = "__rimepulse_create_new_group__"

    @State private var code: String = ""
    @State private var priority: String = ""
    @State private var note: String = ""
    @State private var selectedDictID: URL?
    @State private var groupNames: [String] = []
    @State private var selectedGroupName: String = ""
    @State private var newGroupNameDraft: String = ""

    private var selectedDict: DictFileInfo? {
        workspaceStore.dictFiles.first(where: { $0.id == selectedDictID })
    }

    private var aiSuggestedGroup: String? {
        pulseStore.aiSuggestedGroups[candidate.word]
    }

    private var resolvedGroupName: String? {
        guard !groupNames.isEmpty else { return nil }
        if selectedGroupName == Self.createNewGroupTag {
            let trimmed = newGroupNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return selectedGroupName.isEmpty ? nil : selectedGroupName
    }

    private var canSubmit: Bool {
        guard selectedDict != nil,
              !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if selectedGroupName == Self.createNewGroupTag {
            return !newGroupNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    var body: some View {
        let matches = workspaceStore.codeMatches(for: code)

        VStack(alignment: .leading, spacing: 14) {
            // 顶部标题
            HStack {
                Text("加入词库")
                    .font(.headline)
                Spacer()
                Text(candidate.word)
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
            }

            // 编码、权重、备注
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text("编码")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                    TextField("输入编码", text: $code)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit { submit() }
                }

                HStack(spacing: 8) {
                    Text("权重")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                    TextField("可选", text: $priority)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 76)
                        .onSubmit { submit() }

                    Text("备注")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("可选", text: $note)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { submit() }
                }

                // 目标词库选择
                HStack(spacing: 8) {
                    Text("目标词库")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                    Picker("目标词库", selection: $selectedDictID) {
                        ForEach(workspaceStore.dictFiles) { file in
                            Text(file.displayName).tag(Optional(file.id))
                        }
                    }
                    .labelsHidden()
                    .onChange(of: selectedDictID) { _, _ in
                        Task { await loadGroupsForSelectedDict() }
                    }
                }

                // 分组模式下显示目标分组选择
                if !groupNames.isEmpty {
                    HStack(spacing: 8) {
                        Text("目标分组")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .trailing)

                        Picker("目标分组", selection: $selectedGroupName) {
                            ForEach(groupNames, id: \.self) { name in
                                Text(name == aiSuggestedGroup ? "\(name) ✨" : name)
                                    .tag(name)
                            }
                            Divider()
                            Text("新建分组...").tag(Self.createNewGroupTag)
                        }
                        .labelsHidden()
                    }

                    if selectedGroupName == Self.createNewGroupTag {
                        HStack(spacing: 8) {
                            Spacer().frame(width: 56)
                            TextField("输入新分组名称", text: $newGroupNameDraft)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { submit() }
                        }
                    }
                }
            }

            // 全词库实时同码预览
            if !code.trimmingCharacters(in: .whitespaces).isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(matches.isEmpty ? "全词库无重码" : "全词库同码预览（\(matches.count)）")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(matches.isEmpty ? Color.green : Color.secondary)

                    if !matches.isEmpty {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(matches.prefix(10)) { match in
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
                                        }
                                    }
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 100)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("加入词库") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
            }
        }
        .padding(18)
        .frame(width: 380)
        .task {
            code = workspaceStore.suggestCode(for: candidate.word)
            selectedDictID = pulseStore.defaultTargetDict(for: candidate)?.id
            await loadGroupsForSelectedDict()
        }
    }

    private func loadGroupsForSelectedDict() async {
        guard let dict = selectedDict else {
            groupNames = []
            selectedGroupName = ""
            return
        }
        let loaded = await pulseStore.loadGroupNames(for: dict)
        groupNames = loaded
        if let suggested = aiSuggestedGroup, loaded.contains(suggested) {
            selectedGroupName = suggested
        } else {
            selectedGroupName = loaded.first ?? ""
        }
    }

    private func submit() {
        guard canSubmit, let targetFile = selectedDict else { return }
        let targetGroup = resolvedGroupName
        dismiss()
        Task {
            await pulseStore.addCandidate(
                candidate,
                code: code,
                priority: priority,
                note: note,
                to: targetFile,
                groupName: targetGroup
            )
        }
    }
}
