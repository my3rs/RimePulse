import SwiftUI
import RimePulseCore

/// 左侧边栏：采用原生 List(selection:) 获得标准 macOS 圆角选中态，支持分组拖动排序与右键管理
struct SidebarView: View {
    @Environment(DictWorkspaceStore.self) private var store
    @Environment(PulseStore.self) private var pulseStore
    @Environment(AppSettings.self) private var settings

    private enum TopSelection: Hashable {
        case dashboard
        case candidates
        case dict(URL)
    }

    private enum GroupSelection: Hashable {
        case all
        case group(UInt64)
    }

    @State private var renamingDict: DictFileInfo?
    @State private var dictRenameDraft: String = ""
    @State private var isAddingGroup: Bool = false
    @State private var newGroupDraft: String = ""
    @State private var renamingGroup: WordGroup?
    @State private var renameDraft: String = ""
    @State private var deletingGroup: WordGroup?

    /// 当前是否处于分组词库视图（即使尚无分组也显示分组栏，方便随时新建）
    private var isShowingGroupSection: Bool {
        store.activeDestination == .dict && store.currentDict?.isGroupMode == true
    }

    var body: some View {
        VStack(spacing: 0) {
            // 上半区：固定展示「首页看板」「新词发现」与 Rime 词库列表
            List(selection: topSelectionBinding) {
                Section("概览") {
                    if settings.dashboardStatsEnabled {
                        Label("首页", systemImage: "chart.bar.xaxis")
                            .tag(TopSelection.dashboard)
                    }

                    HStack {
                        Label("新词发现", systemImage: "sparkles")
                        Spacer()
                        if !pulseStore.candidates.isEmpty {
                            Text("\(pulseStore.candidates.count)")
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor, in: Capsule())
                        }
                    }
                    .tag(TopSelection.candidates)
                }

                Section("Rime 词库") {
                    if store.dictFiles.isEmpty && !store.isLoading {
                        Text("未发现词库")
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    } else {
                        ForEach(store.dictFiles) { file in
                            dictRow(for: file)
                                .tag(TopSelection.dict(file.id))
                                .contextMenu {
                                    dictContextMenu(for: file)
                                }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(
                minHeight: isShowingGroupSection ? 200 : nil,
                maxHeight: isShowingGroupSection ? 300 : .infinity
            )

            // 下半区：仅在查看分组词库时独立滚动展示分组列表
            if isShowingGroupSection {
                List(selection: groupSelectionBinding) {
                    Section {
                        allGroupsRow
                            .tag(GroupSelection.all)
                        ForEach(store.currentGroups) { group in
                            groupRow(for: group)
                                .tag(GroupSelection.group(group.id))
                                .contextMenu {
                                    groupContextMenu(for: group)
                                }
                        }
                        .onMove { offsets, destination in
                            store.moveGroups(fromOffsets: offsets, toOffset: destination)
                        }
                    } header: {
                        HStack {
                            Text("分组（\(store.currentGroups.count)）")
                            Spacer()
                            Button {
                                newGroupDraft = ""
                                isAddingGroup = true
                            } label: {
                                Image(systemName: "plus")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderless)
                            .help("新建分组")
                        }
                    }
                }
                .listStyle(.sidebar)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            Divider()

            // 左侧栏底部统一设置入口
            SettingsLink {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape")
                        .foregroundStyle(.secondary)
                    Text("设置")
                    Spacer()
                    Text("⌘,")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开偏好设置（⌘,）")
        }
        .animation(.easeInOut(duration: 0.18), value: isShowingGroupSection)
        .onChange(of: settings.dashboardStatsEnabled) { _, enabled in
            if !enabled && store.activeDestination == .dashboard {
                store.activeDestination = .dict
            }
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        .sheet(item: $renamingDict) { file in
            renameDictSheet(for: file)
        }
        .sheet(isPresented: $isAddingGroup) {
            addGroupSheet
        }
        .sheet(item: $renamingGroup) { group in
            renameGroupSheet(for: group)
        }
        .confirmationDialog(
            "确认删除分组「\(deletingGroup?.name ?? "")」？",
            isPresented: Binding(
                get: { deletingGroup != nil },
                set: { if !$0 { deletingGroup = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let group = deletingGroup {
                Button("删除分组及 \(group.words.count) 条词条", role: .destructive) {
                    store.deleteGroup(id: group.id)
                    deletingGroup = nil
                }
            }
            Button("取消", role: .cancel) {
                deletingGroup = nil
            }
        } message: {
            Text("该操作将移除分组内的全部词条（保存前仍可通过刷新放弃更改）。")
        }
    }

    // MARK: - 绑定

    private var topSelectionBinding: Binding<TopSelection?> {
        Binding(
            get: {
                switch store.activeDestination {
                case .dashboard:
                    return .dashboard
                case .candidates:
                    return .candidates
                case .dict:
                    if let url = store.selectedFile?.id {
                        return .dict(url)
                    }
                    return nil
                }
            },
            set: { newSelection in
                guard let newSelection else { return }
                switch newSelection {
                case .dashboard:
                    store.activeDestination = .dashboard
                case .candidates:
                    store.activeDestination = .candidates
                case .dict(let url):
                    store.activeDestination = .dict
                    if url != store.selectedFile?.id,
                       let file = store.dictFiles.first(where: { $0.id == url }) {
                        Task { await store.selectFile(file) }
                    }
                }
            }
        )
    }

    private var groupSelectionBinding: Binding<GroupSelection?> {
        Binding(
            get: {
                if let groupID = store.selectedGroupID {
                    return .group(groupID)
                }
                return .all
            },
            set: { newSelection in
                guard let newSelection else { return }
                switch newSelection {
                case .all:
                    store.selectedGroupID = nil
                case .group(let id):
                    store.selectedGroupID = id
                }
            }
        )
    }

    // MARK: - 行视图与菜单

    private func dictRow(for file: DictFileInfo) -> some View {
        HStack {
            Image(systemName: "doc.text")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.displayName)
                Text(file.fileName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if store.selectedFile?.id == file.id && store.hasUnsavedChanges {
                Circle()
                    .fill(.orange)
                    .frame(width: 7, height: 7)
            }
        }
        .padding(.vertical, 2)
    }

    private var allGroupsRow: some View {
        HStack {
            Label("全部分组", systemImage: "tray.full")
            Spacer()
            Text("\(store.currentDict?.totalWordCount ?? 0)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func groupRow(for group: WordGroup) -> some View {
        HStack {
            Label(group.name, systemImage: "folder")
            Spacer()
            Text("\(group.words.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func dictContextMenu(for file: DictFileInfo) -> some View {
        Button("重命名显示名称...") {
            dictRenameDraft = file.displayName
            renamingDict = file
        }

        if settings.customDisplayNames[file.fileName] != nil {
            Button("恢复默认名称") {
                store.resetDictDisplayName(for: file)
            }
        }

        Divider()

        Button("在 Finder 中显示") {
            store.revealDictInFinder(file)
        }
    }

    private func renameDictSheet(for file: DictFileInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("重命名词库显示名称")
                    .font(.headline)
                Text(file.fileName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            TextField("显示名称", text: $dictRenameDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    confirmDictRename(file)
                }

            HStack {
                Spacer()
                Button("取消") {
                    renamingDict = nil
                }
                .keyboardShortcut(.cancelAction)

                Button("确定") {
                    confirmDictRename(file)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(dictRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func confirmDictRename(_ file: DictFileInfo) {
        let trimmed = dictRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.renameDictDisplayName(for: file, to: trimmed)
        renamingDict = nil
    }

    @ViewBuilder
    private func groupContextMenu(for group: WordGroup) -> some View {
        Button("新建分组...") {
            newGroupDraft = ""
            isAddingGroup = true
        }

        Divider()

        Button("重命名分组...") {
            renameDraft = group.name
            renamingGroup = group
        }

        let otherGroups = store.currentGroups.filter { $0.id != group.id }
        if !otherGroups.isEmpty {
            Menu("合并到") {
                ForEach(otherGroups) { target in
                    Button("\(target.name)（\(target.words.count)）") {
                        store.mergeGroup(sourceID: group.id, into: target.id)
                    }
                }
            }
        }

        Divider()

        Button("删除分组...", role: .destructive) {
            deletingGroup = group
        }
    }

    private var addGroupSheet: some View {
        let trimmed = newGroupDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDuplicate = !trimmed.isEmpty && store.currentGroups.contains(where: { $0.name == trimmed })

        return VStack(alignment: .leading, spacing: 14) {
            Text("新建分组")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                TextField("分组名称", text: $newGroupDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        confirmAddGroup()
                    }

                if isDuplicate {
                    Text("已存在同名分组「\(trimmed)」")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            HStack {
                Spacer()
                Button("取消") {
                    isAddingGroup = false
                }
                .keyboardShortcut(.cancelAction)

                Button("创建") {
                    confirmAddGroup()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || isDuplicate)
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func confirmAddGroup() {
        if store.addGroup(name: newGroupDraft) {
            isAddingGroup = false
        }
    }

    private func renameGroupSheet(for group: WordGroup) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("重命名分组")
                .font(.headline)

            TextField("分组名称", text: $renameDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    confirmRename(group)
                }

            HStack {
                Spacer()
                Button("取消") {
                    renamingGroup = nil
                }
                .keyboardShortcut(.cancelAction)

                Button("确定") {
                    confirmRename(group)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func confirmRename(_ group: WordGroup) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.renameGroup(id: group.id, to: trimmed)
        renamingGroup = nil
    }
}
