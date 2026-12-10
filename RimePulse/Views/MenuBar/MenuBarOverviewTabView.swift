import RimePulseCore
import SwiftUI

/// 菜单栏单页核心概览视图：整合 2x3 圆环网格、Top 3 待处理新词快捷加词、四档字数概览、可点击词库占比条与点阵热力图
struct MenuBarOverviewTabView: View {
    @Environment(PulseStore.self) private var pulseStore
    @Environment(DictWorkspaceStore.self) private var workspaceStore
    @Environment(AppSettings.self) private var settings
    @Environment(\.openWindow) private var openWindow

    /// 占比色块聚合项（支持点击直达对应词库或新词发现）
    private struct ShareSegment: Identifiable {
        let id: String
        let label: String
        let dictFileName: String?
        let isUnindexed: Bool
        let count: Int
        let ratio: Double
        let layoutWeight: Double
        let palette: MenuBarTheme.SharePalette
    }

    // MARK: - 2x3 圆环与指标派生计算

    /// 近 7 天整体高频词词库命中率（按频次加权）
    private var overallHitProgress: Double {
        let words = pulseStore.menuBarWeekTopWords
        let total = words.reduce(0) { $0 + $1.count }
        guard total > 0 else { return 0 }
        let hit = words.reduce(0) { acc, stat in
            workspaceStore.wordLocations(for: stat.word).isEmpty ? acc : acc + stat.count
        }
        return Double(hit) / Double(total)
    }

    /// 近 7 天中文与英文分别的词库命中率
    private var splitLanguageHitProgress: (chinese: Double, english: Double) {
        var cnTotal = 0, cnHit = 0
        var enTotal = 0, enHit = 0

        for stat in pulseStore.menuBarWeekTopWords {
            let isHit = !workspaceStore.wordLocations(for: stat.word).isEmpty
            if WubiEncoder.isPureEnglishWord(stat.word) {
                enTotal += stat.count
                if isHit { enHit += stat.count }
            } else {
                cnTotal += stat.count
                if isHit { cnHit += stat.count }
            }
        }

        let cnRatio = cnTotal > 0 ? Double(cnHit) / Double(cnTotal) : 0
        let enRatio = enTotal > 0 ? Double(enHit) / Double(enTotal) : 0
        return (cnRatio, enRatio)
    }

    /// 今日目标字数达成率与峰值速度达标率（峰值基准 200 字/分）
    private var todayGoalProgress: (chars: Double, peakSpeed: Double) {
        let goal = Double(max(500, settings.dailyCharGoal))
        let charsRatio = Double(pulseStore.menuBarTodaySummary.totalChars) / goal
        let peakRatio = pulseStore.menuBarTodaySummary.peakCPM / 200.0
        return (min(1.0, charsRatio), min(1.0, peakRatio))
    }

    /// 新词养护处理率与近 7 天捕获活跃天数比
    private var curationProgress: (processed: Double, weeklyCapture: Double) {
        let processed = pulseStore.menuBarCandidateSummary.processedRatio
        let activeCaptureDays = pulseStore.dailyStats.filter { $0.totalCount > 0 }.count
        let weeklyCapture = Double(activeCaptureDays) / 7.0
        return (processed, min(1.0, weeklyCapture))
    }

    /// 近 30 天打字活跃天数与占比
    private var monthlyActiveStats: (ratio: Double, days: Int) {
        let recent30 = pulseStore.menuBarHeatmapMetrics.suffix(30)
        guard !recent30.isEmpty else { return (0, 0) }
        let activeDays = recent30.filter { $0.charCount > 0 }.count
        return (Double(activeDays) / 30.0, activeDays)
    }

    /// 高频词按词库归属聚合的前 4 大分段（超过 4 项合并为「其他」）
    private var shareBreakdown: (segments: [ShareSegment], totalHits: Int) {
        let words = pulseStore.menuBarShareTopWords
        let total = words.reduce(0) { $0 + $1.count }
        guard total > 0 else { return ([], 0) }

        var buckets: [String: (label: String, fileName: String?, isUnindexed: Bool, count: Int)] = [:]
        for item in words {
            if let primary = workspaceStore.wordLocations(for: item.word).first {
                let key = primary.dictFileName
                var existing = buckets[key] ?? (primary.dictDisplayName, primary.dictFileName, false, 0)
                existing.count += item.count
                buckets[key] = existing
            } else {
                let key = "__unindexed__"
                var existing = buckets[key] ?? ("未收录", nil, true, 0)
                existing.count += item.count
                buckets[key] = existing
            }
        }

        let sorted = buckets.values.sorted { $0.count > $1.count }
        var topItems: [(label: String, fileName: String?, isUnindexed: Bool, count: Int)] = []
        if sorted.count <= 4 {
            topItems = sorted
        } else {
            topItems = Array(sorted.prefix(3))
            let restCount = sorted.dropFirst(3).reduce(0) { $0 + $1.count }
            topItems.append(("其他", nil, false, restCount))
        }

        let rawRatios = topItems.map { Double($0.count) / Double(total) }
        let clampedWeights = rawRatios.map { max(0.11, $0) }
        let weightSum = max(0.001, clampedWeights.reduce(0, +))

        let segments = topItems.enumerated().map { idx, entry in
            let palette = MenuBarTheme.sharePalettes[idx % MenuBarTheme.sharePalettes.count]
            return ShareSegment(
                id: entry.fileName ?? entry.label,
                label: entry.label,
                dictFileName: entry.fileName,
                isUnindexed: entry.isUnindexed,
                count: entry.count,
                ratio: rawRatios[idx],
                layoutWeight: clampedWeights[idx] / weightSum,
                palette: palette
            )
        }
        return (segments, total)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            bentoGaugeGrid

            if !pulseStore.candidates.isEmpty {
                quickCandidatesSection
            }

            horizonOverviewSection
            sourceShareSection
            MenuBarActivitySection(metrics: pulseStore.menuBarHeatmapMetrics)
        }
    }

    // MARK: - 1. 2x3 核心圆环与指标卡网格

    private var bentoGaugeGrid: some View {
        let langSplit = splitLanguageHitProgress
        let todayGoal = todayGoalProgress
        let curation = curationProgress
        let monthly = monthlyActiveStats
        let weekSummary = pulseStore.menuBarWeekSummary
        let avgCPMValue = weekSummary.averageCPM > 0
            ? "\(Int(round(weekSummary.averageCPM)))"
            : "0"
        let speedCaption = weekSummary.peakCPM > 0
            ? "峰值 \(Int(round(weekSummary.peakCPM))) 字/分"
            : "近 7 天平均速度"

        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
            spacing: 10
        ) {
            SingleRingBentoCard(
                title: "词库命中",
                badgeText: "核心",
                progress: overallHitProgress,
                caption: "近 7 天"
            )

            DualRingBentoCard(
                title: "中 / 英覆盖",
                leftProgress: langSplit.chinese,
                leftLabel: "中文",
                rightProgress: langSplit.english,
                rightLabel: "英文"
            )

            ConcentricRingBentoCard(
                title: "今日目标",
                innerProgress: todayGoal.chars,
                innerLabel: "字数",
                outerProgress: todayGoal.peakSpeed,
                outerLabel: "峰值",
                outerColor: MenuBarTheme.neonCoral
            )

            Button {
                openCandidatesInMainWindow()
            } label: {
                ConcentricRingBentoCard(
                    title: "新词养护",
                    innerProgress: curation.processed,
                    innerLabel: "处理率",
                    outerProgress: curation.weeklyCapture,
                    outerLabel: "本周",
                    outerColor: MenuBarTheme.neonAmber
                )
            }
            .buttonStyle(.plain)
            .help("点击前往主窗口「新词发现」")

            SingleRingBentoCard(
                title: "月度活跃",
                progress: monthly.ratio,
                caption: "近 30 天 (\(monthly.days)天)"
            )

            BigMetricBentoCard(
                title: "输入均速",
                valueText: avgCPMValue,
                unitText: "字/分",
                caption: speedCaption
            )
        }
    }

    // MARK: - 2. 待收录高频新词快捷栏（合并自原新词发现页，仅在有待处理新词时紧凑显示前 3 条）

    private var quickCandidatesSection: some View {
        let topCandidates = Array(pulseStore.candidates.prefix(3))

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("待收录新词")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.90))

                Text("\(pulseStore.candidates.count)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color(red: 0.36, green: 0.95, blue: 0.54))
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color(red: 0.10, green: 0.28, blue: 0.17)))
                    .overlay(
                        Capsule()
                            .strokeBorder(Color(red: 0.25, green: 0.78, blue: 0.42).opacity(0.45), lineWidth: 0.7)
                    )

                Spacer()

                Button {
                    openCandidatesInMainWindow()
                } label: {
                    HStack(spacing: 3) {
                        Text("全部管理")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                }
                .buttonStyle(.plain)
            }

            MenuBarGlassCard(cornerRadius: 12, padding: 8) {
                VStack(spacing: 6) {
                    ForEach(Array(topCandidates.enumerated()), id: \.element.id) { index, item in
                        quickCandidateRow(item)
                        if index < topCandidates.count - 1 {
                            Divider()
                                .overlay(Color.white.opacity(0.05))
                        }
                    }
                }
            }
        }
    }

    private func quickCandidateRow(_ item: CandidateWord) -> some View {
        let code = workspaceStore.suggestCode(for: item.word)
        let targetDictName = pulseStore.defaultTargetDict(for: item)?.displayName ?? "默认词库"

        return HStack(spacing: 8) {
            Text(item.word)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            if !code.isEmpty {
                Text("\(code) · \(targetDictName)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.42))
                    .lineLimit(1)
            } else {
                Text("需手动填码")
                    .font(.system(size: 10))
                    .foregroundStyle(MenuBarTheme.neonAmber.opacity(0.85))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Text("\(item.count)次")
                .font(.system(size: 10, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.46))

            Button {
                if !code.isEmpty {
                    Task { await pulseStore.quickAddCandidate(item, customCode: code) }
                } else {
                    openCandidatesInMainWindow()
                }
            } label: {
                Text(code.isEmpty ? "填码" : "+ 加词")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.36, green: 0.96, blue: 0.54))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color(red: 0.10, green: 0.29, blue: 0.17)))
                    .overlay(
                        Capsule()
                            .strokeBorder(Color(red: 0.25, green: 0.78, blue: 0.42).opacity(0.45), lineWidth: 0.7)
                    )
            }
            .buttonStyle(.plain)
            .help(code.isEmpty ? "前往主窗口手动填码" : "一键加入「\(targetDictName)」")

            Button {
                Task { await pulseStore.ignoreCandidate(item) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white.opacity(0.05)))
            }
            .buttonStyle(.plain)
            .help("忽略该候选词")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
    }

    // MARK: - 3. 输入字数概览（今日 / 7天 / 30天 / 1年）

    private var horizonOverviewSection: some View {
        let horizon = pulseStore.menuBarHorizon
        return VStack(alignment: .leading, spacing: 9) {
            Text("输入字数概览")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))

            HStack(spacing: 0) {
                horizonColumn(label: "今日", count: horizon.dayChars)
                horizonColumn(label: "近 7 天", count: horizon.weekChars)
                horizonColumn(label: "近 30 天", count: horizon.monthChars)
                horizonColumn(label: "近 1 年", count: horizon.yearChars)
            }
        }
    }

    private func horizonColumn(label: String, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.48))

            Text(CompactCountFormatter.format(count))
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("累计 \(count.formatted()) 字")
    }

    // MARK: - 4. 高频词词库占比（1D / 1W / 1M / 1Y 可点击直达词库的宝石色块条）

    private var sourceShareSection: some View {
        @Bindable var bindablePulse = pulseStore
        let breakdown = shareBreakdown

        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("高频词词库占比")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.56))

                Spacer()

                MenuBarPillPicker(
                    options: MenuBarShareRange.allCases,
                    selection: $bindablePulse.menuBarShareRange,
                    titleProvider: \.rawValue
                )
            }

            if breakdown.segments.isEmpty {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .overlay(
                        Text("日常打字后自动统计各词库命中分布")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.42))
                    )
                    .frame(height: 36)
            } else {
                GeometryReader { proxy in
                    let spacing: CGFloat = 4
                    let count = breakdown.segments.count
                    let usableWidth = max(10, proxy.size.width - CGFloat(max(0, count - 1)) * spacing)

                    HStack(spacing: spacing) {
                        ForEach(breakdown.segments) { segment in
                            let blockWidth = usableWidth * CGFloat(segment.layoutWeight)
                            let percent = Int(round(segment.ratio * 100))
                            let labelText = blockWidth >= 96
                                ? "\(segment.label) \(percent)%"
                                : "\(percent)%"

                            Button {
                                handleSegmentTap(segment)
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [segment.palette.topFill, segment.palette.bottomFill],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                        )

                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [Color.white.opacity(0.10), Color.clear],
                                                startPoint: .top,
                                                endPoint: .center
                                            )
                                        )

                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: [segment.palette.topBorder, segment.palette.bottomBorder],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            ),
                                            lineWidth: 1
                                        )

                                    Text(labelText)
                                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(.white)
                                        .shadow(color: .black.opacity(0.28), radius: 1, y: 1)
                                        .lineLimit(1)
                                        .padding(.horizontal, 6)
                                }
                                .frame(width: blockWidth, height: 36)
                                .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
                            }
                            .buttonStyle(.plain)
                            .help(segmentHelpText(segment, percent: percent))
                        }
                    }
                }
                .frame(height: 36)

                // 底部可点击彩色圆点图例 + 总计命中频次
                HStack(spacing: 10) {
                    ForEach(breakdown.segments) { segment in
                        let percent = Int(round(segment.ratio * 100))
                        Button {
                            handleSegmentTap(segment)
                        } label: {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(segment.palette.dot)
                                    .frame(width: 5.5, height: 5.5)
                                Text(segment.label)
                                    .foregroundStyle(Color.white.opacity(0.86))
                                    .lineLimit(1)
                                Text("\(percent)%")
                                    .foregroundStyle(Color.white.opacity(0.48))
                                    .monospacedDigit()
                            }
                            .font(.system(size: 10.5, weight: .medium))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: 4)

                    Text("\(CompactCountFormatter.format(breakdown.totalHits)) 次命中")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.45))
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: - 跳转辅助

    private func openCandidatesInMainWindow() {
        workspaceStore.activeDestination = .candidates
        AppDelegate.activateMainApp()
        openWindow(id: "main")
    }

    private func handleSegmentTap(_ segment: ShareSegment) {
        if let fileName = segment.dictFileName {
            AppDelegate.activateMainApp()
            openWindow(id: "main")
            Task {
                await workspaceStore.openDict(fileName: fileName, groupName: nil)
            }
        } else if segment.isUnindexed {
            openCandidatesInMainWindow()
        }
    }

    private func segmentHelpText(_ segment: ShareSegment, percent: Int) -> String {
        let base = "\(segment.label)：\(segment.count) 次（\(percent)%）"
        if segment.dictFileName != nil {
            return "\(base) · 点击打开该词库"
        } else if segment.isUnindexed {
            return "\(base) · 点击前往新词发现"
        }
        return base
    }
}
