import Charts
import RimePulseCore
import SwiftUI

/// 首页数据看板：展示输入速度、输入数量、每日趋势、高频词词库/分组分布与全量高频词榜
struct DashboardView: View {
    @Environment(PulseStore.self) private var pulseStore
    @Environment(DictWorkspaceStore.self) private var workspaceStore
    @Environment(AppSettings.self) private var settings

    private enum TrendMode: String, CaseIterable, Identifiable {
        case chars = "输入字数"
        case speed = "日均速度"
        var id: String { rawValue }
    }

    /// 单个词库/分组的高频词命中聚合项
    private struct DistributionBucket: Identifiable {
        let id: String
        let label: String
        let dictFileName: String?
        let groupName: String?
        let count: Int
        let ratio: Double
        let isUnindexed: Bool
    }

    @State private var trendMode: TrendMode = .chars
    @State private var addingWord: CandidateWord?

    /// 高频词与对应词库/分组归属列表
    private var enrichedTopWords: [(stat: FrequentWordStat, locations: [WordLocation])] {
        pulseStore.topFrequentWords.map { stat in
            (stat, workspaceStore.wordLocations(for: stat.word))
        }
    }

    /// 高频词词库命中率（按出现频次加权）
    private var hitRateText: String {
        let total = enrichedTopWords.reduce(0) { $0 + $1.stat.count }
        guard total > 0 else { return "—" }
        let indexed = enrichedTopWords
            .filter { !$0.locations.isEmpty }
            .reduce(0) { $0 + $1.stat.count }
        let percent = Double(indexed) / Double(total) * 100.0
        return String(format: "%.1f%%", percent)
    }

    /// 高频词落在各词库（及分组）的频次分布
    private var distributionBuckets: [DistributionBucket] {
        let total = enrichedTopWords.reduce(0) { $0 + $1.stat.count }
        guard total > 0 else { return [] }

        var counts: [String: (label: String, file: String?, group: String?, count: Int, unindexed: Bool)] = [:]
        for item in enrichedTopWords {
            if let primary = item.locations.first {
                let key = primary.id
                if var existing = counts[key] {
                    existing.count += item.stat.count
                    counts[key] = existing
                } else {
                    counts[key] = (primary.displayLabel, primary.dictFileName, primary.groupName, item.stat.count, false)
                }
            } else {
                let key = "__unindexed__"
                if var existing = counts[key] {
                    existing.count += item.stat.count
                    counts[key] = existing
                } else {
                    counts[key] = ("未收录", nil, nil, item.stat.count, true)
                }
            }
        }

        return counts
            .map { key, value in
                DistributionBucket(
                    id: key,
                    label: value.label,
                    dictFileName: value.file,
                    groupName: value.group,
                    count: value.count,
                    ratio: Double(value.count) / Double(total),
                    isUnindexed: value.unindexed
                )
            }
            .sorted { $0.count > $1.count }
            .prefix(8)
            .map { $0 }
    }

    var body: some View {
        @Bindable var bindablePulse = pulseStore

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                captureStatusBanner
                kpiGrid
                chartsRow
                frequentWordsCard
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("首页")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("统计范围", selection: $bindablePulse.dashboardRange) {
                    ForEach(DashboardTimeRange.allCases) { range in
                        Text(range.rawValue).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await pulseStore.reloadDashboard() }
                } label: {
                    Label("刷新看板", systemImage: "arrow.clockwise")
                }
                .help("刷新看板统计数据")
            }
        }
        .sheet(item: $addingWord) { candidate in
            AddCandidateSheet(candidate: candidate)
                .environment(pulseStore)
                .environment(workspaceStore)
        }
        .task {
            await pulseStore.reloadDashboard()
        }
    }

    // MARK: - 采集通道状态提示（仅在未就绪时显示）

    @ViewBuilder
    private var captureStatusBanner: some View {
        if !settings.pulseEnabled {
            HStack(spacing: 10) {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(.orange)
                Text("后台输入捕获已暂停，开启后将自动统计输入速度、字数与高频词。")
                    .font(.callout)
                Spacer()
                Button("立即开启") {
                    settings.pulseEnabled = true
                    pulseStore.syncWatchersWithSettings()
                }
                .controlSize(.small)
            }
            .padding(12)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        } else if settings.chineseCaptureEnabled && !pulseStore.hasInstalledChineseLogger {
            HStack(spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.blue)
                Text("尚未安装 Rime 上屏监听脚本，中文输入速度与高频词暂未采集（请在左下角「设置」中一键安装）。")
                    .font(.callout)
                Spacer()
            }
            .padding(12)
            .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        } else if settings.englishCaptureEnabled && !pulseStore.hasInputMonitoringPermission {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(.orange)
                Text("英文输入监听尚未授予「输入监控」权限，当前仅统计 Rime 上屏输入。")
                    .font(.callout)
                Spacer()
                Button("刷新权限") {
                    pulseStore.refreshPermissionStatus()
                }
                .controlSize(.small)
            }
            .padding(12)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    // MARK: - 顶部 KPI 卡片

    private var kpiGrid: some View {
        let summary = pulseStore.dashboardSummary
        let avgCPM = summary.averageCPM > 0 ? "\(Int(round(summary.averageCPM))) 字/分" : "—"
        let peakText = summary.peakCPM > 0 ? "峰值 \(Int(round(summary.peakCPM))) 字/分" : "持续输入后自动统计"

        let rangeLabel = pulseStore.dashboardRange.rawValue

        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4),
            spacing: 12
        ) {
            kpiCard(
                title: "\(rangeLabel)输入速度",
                value: avgCPM,
                subtitle: peakText,
                systemImage: "gauge.with.dots.needle.67percent",
                tint: .blue
            )

            kpiCard(
                title: "\(rangeLabel)输入数量",
                value: "\(summary.totalChars.formatted()) 字",
                subtitle: "共 \(summary.totalWords.formatted()) 次上屏",
                systemImage: "keyboard",
                tint: .teal
            )

            kpiCard(
                title: "\(rangeLabel)词库命中率",
                value: hitRateText,
                subtitle: "已索引 \(workspaceStore.dictFiles.count) 个词库",
                systemImage: "books.vertical",
                tint: .indigo
            )

            Button {
                workspaceStore.activeDestination = .candidates
            } label: {
                kpiCard(
                    title: "待处理新词",
                    value: "\(pulseStore.candidates.count) 词",
                    subtitle: pulseStore.candidates.isEmpty ? "词库状态良好" : "点击前往新词发现",
                    systemImage: "sparkles",
                    tint: .orange
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func kpiCard(
        title: String,
        value: String,
        subtitle: String,
        systemImage: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: systemImage)
                    .font(.callout)
                    .foregroundStyle(tint)
            }

            Text(value)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    // MARK: - 中间双图区域

    private var chartsRow: some View {
        HStack(alignment: .top, spacing: 14) {
            trendChartCard
                .frame(maxWidth: .infinity)
            distributionCard
                .frame(maxWidth: .infinity)
        }
    }

    private var trendChartCard: some View {
        let isToday = pulseStore.dashboardRange == .today
        let metrics = pulseStore.dailyInputMetrics
        let hourly = pulseStore.todayHourlyMetrics
        let hasData = isToday ? hourly.contains { $0.charCount > 0 } : metrics.contains { $0.charCount > 0 }
        let subtitle = isToday
            ? "今日 0–23 时分时段活跃打字统计"
            : "近 \(pulseStore.dashboardRange.trendDays) 天活跃打字统计"

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isToday ? "今日分时趋势" : "输入趋势")
                        .font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Picker("指标", selection: $trendMode) {
                    ForEach(TrendMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 148)
            }

            if hasData {
                if isToday {
                    Chart(hourly) { item in
                        if trendMode == .chars {
                            BarMark(
                                x: .value("时段", item.hour),
                                y: .value("字数", item.charCount)
                            )
                            .foregroundStyle(Color.accentColor.gradient)
                            .cornerRadius(3)
                        } else {
                            LineMark(
                                x: .value("时段", item.hour),
                                y: .value("字/分", item.averageCPM)
                            )
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(Color.teal)
                            .lineStyle(StrokeStyle(lineWidth: 2.5))

                            if item.averageCPM > 0 {
                                PointMark(
                                    x: .value("时段", item.hour),
                                    y: .value("字/分", item.averageCPM)
                                )
                                .foregroundStyle(Color.teal)
                            }
                        }
                    }
                    .chartXScale(domain: 0...23)
                    .chartXAxis {
                        AxisMarks(values: [0, 4, 8, 12, 16, 20, 23]) { value in
                            if let hour = value.as(Int.self) {
                                AxisValueLabel("\(hour)时")
                            }
                        }
                    }
                    .frame(height: 190)
                } else {
                    Chart(metrics) { item in
                        if trendMode == .chars {
                            BarMark(
                                x: .value("日期", item.date, unit: .day),
                                y: .value("字数", item.charCount)
                            )
                            .foregroundStyle(Color.accentColor.gradient)
                            .cornerRadius(4)
                        } else {
                            LineMark(
                                x: .value("日期", item.date, unit: .day),
                                y: .value("字/分", item.averageCPM)
                            )
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(Color.teal)
                            .lineStyle(StrokeStyle(lineWidth: 2.5))

                            PointMark(
                                x: .value("日期", item.date, unit: .day),
                                y: .value("字/分", item.averageCPM)
                            )
                            .foregroundStyle(Color.teal)
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: metrics.count > 7 ? 2 : 1)) { value in
                            AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                        }
                    }
                    .frame(height: 190)
                }
            } else {
                emptyChartPlaceholder(
                    title: "暂无输入趋势数据",
                    description: "开启后台捕获并日常打字后，这里会自动绘制输入量与速度曲线。"
                )
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private var distributionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("高频词词库 / 分组分布")
                    .font(.headline)
                Text("统计高频词主要落在哪张词库及分组（点击可跳转）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if distributionBuckets.isEmpty {
                emptyChartPlaceholder(
                    title: "暂无归属分布数据",
                    description: "捕获高频词后将自动匹配全词库与分组归属。"
                )
            } else {
                VStack(spacing: 10) {
                    ForEach(distributionBuckets) { bucket in
                        distributionRow(bucket)
                    }
                }
                .frame(minHeight: 190, alignment: .top)
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func distributionRow(_ bucket: DistributionBucket) -> some View {
        let barColor: Color = bucket.isUnindexed ? .orange : .accentColor
        let percentText = String(format: "%.1f%%", bucket.ratio * 100.0)

        return Button {
            if let fileName = bucket.dictFileName {
                Task { await workspaceStore.openDict(fileName: fileName, groupName: bucket.groupName) }
            } else {
                workspaceStore.activeDestination = .candidates
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: bucket.isUnindexed ? "sparkles" : (bucket.groupName != nil ? "folder" : "doc.text"))
                        .font(.caption)
                        .foregroundStyle(barColor)
                    Text(bucket.label)
                        .font(.callout)
                        .lineLimit(1)
                    Spacer()
                    Text("\(bucket.count) 次 · \(percentText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.06))
                        Capsule()
                            .fill(barColor.opacity(0.85))
                            .frame(width: max(4, proxy.size.width * bucket.ratio))
                    }
                }
                .frame(height: 6)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 高频词 Top 榜（统一展示，不区分中英文）

    private var frequentWordsCard: some View {
        let items = enrichedTopWords
        let maxCount = max(1, items.first?.stat.count ?? 1)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(pulseStore.dashboardRange.rawValue)高频词 Top 榜")
                        .font(.headline)
                    Text("展示最常输入的词条及其所在词库/分组位置")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !items.isEmpty {
                    Text("共 \(items.count) 个高频词")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            if items.isEmpty {
                emptyChartPlaceholder(
                    title: "暂无高频词记录",
                    description: "日常输入后，这里会汇总你的高频词并标注其所属词库或分组。"
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.stat.id) { index, item in
                        frequentWordRow(rank: index + 1, stat: item.stat, locations: item.locations, maxCount: maxCount)
                        if index < items.count - 1 {
                            Divider()
                                .padding(.leading, 34)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func frequentWordRow(
        rank: Int,
        stat: FrequentWordStat,
        locations: [WordLocation],
        maxCount: Int
    ) -> some View {
        HStack(spacing: 12) {
            Text("\(rank)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(rank <= 3 ? Color.accentColor : .secondary)
                .monospacedDigit()
                .frame(width: 24, alignment: .trailing)

            Text(stat.word)
                .font(.body.weight(.medium))
                .frame(minWidth: 96, alignment: .leading)
                .lineLimit(1)

            // 相对频次条
            GeometryReader { proxy in
                let ratio = Double(stat.count) / Double(maxCount)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.05))
                    Capsule()
                        .fill(Color.accentColor.opacity(0.45))
                        .frame(width: max(4, proxy.size.width * ratio))
                }
            }
            .frame(width: 110, height: 6)

            Text("\(stat.count) 次")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 52, alignment: .trailing)

            Spacer(minLength: 8)

            // 词库 / 分组归属标签
            if locations.isEmpty {
                Button {
                    let kind: CandidateWordKind = WubiEncoder.isPureEnglishWord(stat.word) ? .english : .chinese
                    addingWord = CandidateWord(
                        word: stat.word,
                        kind: kind,
                        count: stat.count,
                        firstSeen: stat.lastUsed,
                        lastSeen: stat.lastUsed,
                        status: .active
                    )
                } label: {
                    Label("未收录 · 加词", systemImage: "plus.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("将该高频词加入词库")
            } else {
                HStack(spacing: 6) {
                    ForEach(locations.prefix(2)) { loc in
                        Button {
                            Task {
                                await workspaceStore.openDict(
                                    fileName: loc.dictFileName,
                                    groupName: loc.groupName
                                )
                            }
                        } label: {
                            Text(loc.displayLabel)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("跳转到 \(loc.displayLabel)")
                    }
                    if locations.count > 2 {
                        Text("+\(locations.count - 2)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func emptyChartPlaceholder(title: String, description: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Text(description)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 150)
    }
}
