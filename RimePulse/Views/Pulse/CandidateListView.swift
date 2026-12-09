import Charts
import RimePulseCore
import SwiftUI

/// 新词候选榜主视图：包含近 7 天捕获趋势图、中英文筛选与一键加词/忽略闭环
struct CandidateListView: View {
    @Environment(PulseStore.self) private var pulseStore
    @Environment(DictWorkspaceStore.self) private var workspaceStore
    @Environment(AppSettings.self) private var settings

    private enum KindFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case chinese = "中文"
        case english = "英文"
        var id: String { rawValue }
    }

    @State private var kindFilter: KindFilter = .all
    @State private var addingCandidate: CandidateWord?
    @State private var aiReviews: [AICandidateReview]?
    @State private var aiErrorMessage: String?

    private var filteredCandidates: [CandidateWord] {
        switch kindFilter {
        case .all:
            return pulseStore.candidates
        case .chinese:
            return pulseStore.candidates.filter { $0.kind == .chinese }
        case .english:
            return pulseStore.candidates.filter { $0.kind == .english }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 通道 1（中文）尚未安装监听脚本时给出引导
            if settings.pulseEnabled && settings.chineseCaptureEnabled && !pulseStore.hasInstalledChineseLogger {
                chineseSetupBanner
                Divider()
            }

            // 通道 2（英文）未授权输入监控时给出权限引导
            if settings.pulseEnabled && settings.englishCaptureEnabled && !pulseStore.hasInputMonitoringPermission {
                permissionBanner
                Divider()
            }

            // 顶部统计与趋势图
            headerTrendSection
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

            Divider()

            // 筛选栏：三段选择器水平居中，右侧按需展示轻提示
            ZStack {
                Picker("类型", selection: $kindFilter) {
                    ForEach(KindFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)

                HStack {
                    Spacer()
                    if let notice = pulseStore.statusNotice {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)

            Divider()

            // 候选新词列表
            if filteredCandidates.isEmpty {
                ContentUnavailableView(
                    "暂无高频新词候选",
                    systemImage: "sparkles",
                    description: Text("日常输入达到 \(settings.candidateThreshold) 次且尚未收录的词会自动出现在这里。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredCandidates) { item in
                    candidateRow(for: item)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .navigationTitle("新词发现")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    runAIReview()
                } label: {
                    if pulseStore.isReviewingWithAI {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("AI 筛选去噪", systemImage: "wand.and.stars")
                    }
                }
                .help("使用 AI 识别并过滤残缺碎片与噪音词")
                .disabled(pulseStore.isReviewingWithAI || pulseStore.candidates.isEmpty)
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    settings.pulseEnabled.toggle()
                    pulseStore.syncWatchersWithSettings()
                } label: {
                    Label(
                        settings.pulseEnabled ? "暂停捕获" : "恢复捕获",
                        systemImage: settings.pulseEnabled ? "pause.circle" : "play.circle"
                    )
                }
                .help(settings.pulseEnabled ? "暂停新词捕获" : "恢复新词捕获")

                Button {
                    Task { await pulseStore.reload() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .help("刷新候选列表")
            }
        }
        .sheet(item: $addingCandidate) { candidate in
            AddCandidateSheet(candidate: candidate)
                .environment(workspaceStore)
                .environment(pulseStore)
        }
        .sheet(
            isPresented: Binding(
                get: { aiReviews != nil },
                set: { if !$0 { aiReviews = nil } }
            )
        ) {
            if let reviews = aiReviews {
                AIReviewCandidatesSheet(reviews: reviews) { wordsToIgnore in
                    Task { await pulseStore.ignoreWords(wordsToIgnore) }
                }
            }
        }
        .alert(
            "AI 筛选去噪失败",
            isPresented: Binding(
                get: { aiErrorMessage != nil },
                set: { if !$0 { aiErrorMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) {
                aiErrorMessage = nil
            }
        } message: {
            Text(aiErrorMessage ?? "")
        }
        .task {
            await pulseStore.reload()
        }
    }

    // MARK: - 子视图

    private var chineseSetupBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "puzzlepiece.extension.fill")
                .foregroundStyle(Color.accentColor)
            Text("中文词捕获尚未挂载到鼠须管方案，请在左下角「设置」中一键安装。")
                .font(.callout)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
    }

    private var permissionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(.orange)
            Text("英文词捕获需要授予「输入监控」权限，授权后重新开启即可生效。")
                .font(.callout)
            Spacer()
            Button("前往授权") {
                EnglishWordTap.requestPermissionAndOpenSettings()
            }
            .controlSize(.small)
            Button("刷新状态") {
                pulseStore.refreshPermissionStatus()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
    }

    private var headerTrendSection: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("近 7 天捕获趋势")
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text("待处理 \(pulseStore.candidates.count) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 110, alignment: .leading)

            Chart(pulseStore.dailyStats) { stat in
                BarMark(
                    x: .value("日期", shortDayLabel(stat.date)),
                    y: .value("次数", stat.chineseCount)
                )
                .foregroundStyle(by: .value("类型", "中文"))
                .cornerRadius(3)

                BarMark(
                    x: .value("日期", shortDayLabel(stat.date)),
                    y: .value("次数", stat.englishCount)
                )
                .foregroundStyle(by: .value("类型", "英文"))
                .cornerRadius(3)
            }
            .chartForegroundStyleScale([
                "中文": Color.accentColor,
                "英文": Color.teal
            ])
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3))
            }
            .frame(height: 82)
        }
    }

    private func candidateRow(for item: CandidateWord) -> some View {
        let suggestedCode = workspaceStore.suggestCode(for: item.word)

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.word)
                    .font(.body)
                    .fontWeight(.medium)

                if !suggestedCode.isEmpty {
                    Text(suggestedCode)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                } else {
                    Text("需手动填码")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Spacer()

            Text("\(item.count) 次")
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())

            Button("加入词库") {
                addingCandidate = item
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button("忽略") {
                Task { await pulseStore.ignoreCandidate(item) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 3)
    }

    private func runAIReview() {
        Task {
            do {
                let results = try await pulseStore.reviewCandidatesWithAI()
                if results.isEmpty {
                    pulseStore.statusNotice = "未返回可审核的候选结果"
                } else {
                    aiReviews = results
                }
            } catch {
                aiErrorMessage = error.localizedDescription
            }
        }
    }

    private func shortDayLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter.string(from: date)
    }
}
