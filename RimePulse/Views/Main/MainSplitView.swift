import SwiftUI

/// 主窗口根视图：NavigationSplitView + 顶部添词栏 + 词条表格 + 底部状态栏
struct MainSplitView: View {
    @Environment(DictWorkspaceStore.self) private var store
    @Environment(PulseStore.self) private var pulseStore
    @State private var isShowingDuplicates: Bool = false

    var body: some View {
        NavigationSplitView {
            SidebarView()
        } detail: {
            switch store.activeDestination {
            case .dashboard:
                DashboardView()
            case .candidates:
                CandidateListView()
            case .dict:
                dictEditorDetail
            }
        }
        .task {
            await store.ensureLoaded()
            await pulseStore.ensureStarted()
        }
    }

    private var dictEditorDetail: some View {
        @Bindable var bindableStore = store
        return VStack(spacing: 0) {
                ZStack {
                    if store.currentDict == nil && !store.isLoading {
                        ContentUnavailableView(
                            "未选择词库",
                            systemImage: "book.closed",
                            description: Text("请从左侧选择一个词库")
                        )
                    } else {
                        WordTableView()
                            .opacity(store.isLoading ? 0.55 : 1.0)
                            .animation(.easeInOut(duration: 0.16), value: store.isLoading)
                    }

                    // 切换大词库时的轻量加载浮层，避免界面静默停顿
                    if store.isLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在加载词库...")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    }
                }
                .animation(.easeInOut(duration: 0.16), value: store.isLoading)

                Divider()
                statusBar
            }
            .navigationTitle(navigationTitle)
            .searchable(text: $bindableStore.searchText, prompt: "搜索词条或编码")
            .toolbar {
                // 组 1：词条编辑
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        store.isShowingAddPopover.toggle()
                    } label: {
                        Label("添加词条", systemImage: "plus")
                    }
                    .help("添加新词条（⌘N）")
                    .disabled(store.currentDict == nil)
                    .popover(
                        isPresented: $bindableStore.isShowingAddPopover,
                        arrowEdge: .bottom
                    ) {
                        AddWordPopoverView()
                            .environment(store)
                    }

                    Button {
                        store.sortCurrentWords()
                    } label: {
                        Label("按编码排序", systemImage: "arrow.up.arrow.down")
                    }
                    .help("按编码字典序与权重降序重排当前列表")
                    .disabled(store.currentDict == nil)
                }

                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }

                // 组 2：保存与热部署
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        Task { await store.saveCurrentDict() }
                    } label: {
                        Label("保存", systemImage: "square.and.arrow.down")
                    }
                    .help("保存当前词库（⌘S）")
                    .tint(store.hasUnsavedChanges ? .accentColor : nil)
                    .disabled(store.currentDict == nil || !store.hasUnsavedChanges)

                    Button {
                        Task { await store.deploySquirrel() }
                    } label: {
                        Label("部署鼠须管", systemImage: "bolt.circle")
                    }
                    .help("重新部署鼠须管（⇧⌘R）")
                    .disabled(store.isDeploying)
                }

                if #available(macOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }

                // 组 3：低频工具菜单
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button("单表查重...", systemImage: "doc.on.doc") {
                            isShowingDuplicates = true
                        }
                        .disabled(store.currentDict == nil)

                        Button("重新扫描 Rime 目录", systemImage: "arrow.clockwise") {
                            Task { await store.refreshDirectory() }
                        }
                        Divider()
                        Button("在 Finder 中打开 Rime 目录", systemImage: "folder") {
                            store.revealRimeDirectoryInFinder()
                        }
                    } label: {
                        Label("更多操作", systemImage: "ellipsis.circle")
                    }
                    .help("更多操作")
                }
            }
            .sheet(isPresented: $isShowingDuplicates) {
                DuplicateWordsSheet()
                    .environment(store)
            }
    }

    private var navigationTitle: String {
        let base = store.selectedFile?.displayName ?? "RimePulse"
        return store.hasUnsavedChanges ? "\(base) • 未保存" : base
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            if let error = store.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(1)
            } else if let status = store.statusMessage {
                Text(status)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if store.encoder != nil {
                Text("五笔取码已就绪")
                    .foregroundStyle(.secondary)
            }
            Text("显示 \(store.displayedWords.count) / 共 \(store.currentDict?.totalWordCount ?? 0) 条")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
