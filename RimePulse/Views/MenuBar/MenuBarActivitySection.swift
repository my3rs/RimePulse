import RimePulseCore
import SwiftUI

/// 菜单栏底部输入活跃度模块：支持「每日点阵热力图 / 每周柱图 / 累计增长曲线」三态切换
struct MenuBarActivitySection: View {
    enum ActivityMode: String, CaseIterable, Identifiable {
        case daily = "每日"
        case weekly = "每周"
        case cumulative = "累计"

        var id: String { rawValue }
    }

    let metrics: [DailyInputMetric]

    @State private var mode: ActivityMode = .daily
    @State private var hoverSummary: String?

    private let columnsCount: Int = 32
    private let rowsCount: Int = 7
    private let cellSpacing: CGFloat = 3.0

    /// 确保始终拥有对齐到今天的连续日期序列（即使无历史记录也能渲染整齐暗格）
    private var normalizedMetrics: [DailyInputMetric] {
        let targetDays = columnsCount * rowsCount
        if metrics.count >= targetDays {
            return Array(metrics.suffix(targetDays))
        }

        let calendar = Calendar(identifier: .gregorian)
        let todayStart = calendar.startOfDay(for: Date())
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        let existingMap = Dictionary(uniqueKeysWithValues: metrics.map { ($0.dateString, $0) })
        return (0..<targetDays).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: todayStart) else {
                return nil
            }
            let key = formatter.string(from: date)
            return existingMap[key] ?? DailyInputMetric(
                dateString: key,
                date: date,
                charCount: 0,
                wordCount: 0,
                activeSeconds: 0,
                peakCPM: 0
            )
        }
    }

    /// 今天在周一..周日（0..6）中的行索引，用于让最后一列精确停在今天
    private var todayWeekdayRow: Int {
        let calendar = Calendar(identifier: .gregorian)
        let lastDate = normalizedMetrics.last?.date ?? Date()
        let weekday = calendar.component(.weekday, from: lastDate) // 周日=1 ... 周六=7
        return (weekday + 5) % 7
    }

    /// 根据列号与行号反查对应日期的输入指标（最后一列未来的星期返回 nil）
    private func metricAt(col: Int, row: Int, source: [DailyInputMetric]) -> DailyInputMetric? {
        guard !source.isEmpty else { return nil }
        let offsetFromToday = (columnsCount - 1 - col) * rowsCount + (todayWeekdayRow - row)
        guard offsetFromToday >= 0 else { return nil }
        let index = source.count - 1 - offsetFromToday
        guard index >= 0 && index < source.count else { return nil }
        return source[index]
    }

    /// 按 32 列聚合每周总字数与代表日期
    private func weeklyTotals(from source: [DailyInputMetric]) -> [(date: Date, chars: Int)] {
        (0..<columnsCount).map { col in
            var sum = 0
            var anchorDate = Date()
            var foundAnchor = false
            for row in 0..<rowsCount {
                if let item = metricAt(col: col, row: row, source: source) {
                    sum += item.charCount
                    if !foundAnchor {
                        anchorDate = item.date
                        foundAnchor = true
                    }
                }
            }
            return (anchorDate, sum)
        }
    }

    /// 提取底部月份刻度位置（避免相邻月份标签重叠）
    private func monthMarkers(from source: [DailyInputMetric]) -> [(col: Int, label: String)] {
        let calendar = Calendar(identifier: .gregorian)
        var markers: [(col: Int, label: String)] = []
        var lastMonth: Int?
        var lastMarkerCol: Int = -10

        for col in 0..<columnsCount {
            guard let firstMetric = metricAt(col: col, row: 0, source: source)
                    ?? metricAt(col: col, row: todayWeekdayRow, source: source) else {
                continue
            }
            let month = calendar.component(.month, from: firstMetric.date)
            if month != lastMonth {
                if col - lastMarkerCol >= 3 {
                    markers.append((col, "\(month)月"))
                    lastMarkerCol = col
                }
                lastMonth = month
            }
        }
        return markers
    }

    var body: some View {
        let data = normalizedMetrics
        let markers = monthMarkers(from: data)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("输入活跃度")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.56))

                if let hoverSummary {
                    Text(hoverSummary)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.78))
                        .lineLimit(1)
                        .transition(.opacity)
                }

                Spacer()

                MenuBarPillPicker(
                    options: ActivityMode.allCases,
                    selection: $mode,
                    titleProvider: \.rawValue
                )
            }

            GeometryReader { proxy in
                let width = proxy.size.width
                let cellSize = max(6, (width - CGFloat(columnsCount - 1) * cellSpacing) / CGFloat(columnsCount))
                let gridHeight = CGFloat(rowsCount) * cellSize + CGFloat(rowsCount - 1) * cellSpacing

                VStack(alignment: .leading, spacing: 6) {
                    Group {
                        switch mode {
                        case .daily:
                            dailyHeatmapCanvas(data: data, cellSize: cellSize, gridHeight: gridHeight)
                                .mask(
                                    HStack(spacing: 0) {
                                        LinearGradient(
                                            colors: [.black.opacity(0.25), .black],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                        .frame(width: 28)
                                        Color.black
                                    }
                                )
                        case .weekly:
                            weeklyBarsCanvas(data: data, cellSize: cellSize, gridHeight: gridHeight)
                        case .cumulative:
                            cumulativeCurveCanvas(data: data, width: width, cellSize: cellSize, gridHeight: gridHeight)
                        }
                    }
                    .frame(width: width, height: gridHeight)

                    // 底部对齐月份刻度行
                    ZStack(alignment: .topLeading) {
                        Color.clear.frame(height: 13)
                        ForEach(markers, id: \.col) { marker in
                            Text(marker.label)
                                .font(.system(size: 10))
                                .foregroundStyle(Color.white.opacity(0.36))
                                .offset(x: min(width - 24, CGFloat(marker.col) * (cellSize + cellSpacing)))
                        }
                    }
                }
            }
            .frame(height: 112)
        }
    }

    // MARK: - 模式 1：7x32 银白灰阶点阵热力图

    private func dailyHeatmapCanvas(
        data: [DailyInputMetric],
        cellSize: CGFloat,
        gridHeight: CGFloat
    ) -> some View {
        let maxChars = max(1, data.map(\.charCount).max() ?? 1)

        return Canvas { context, _ in
            for col in 0..<columnsCount {
                for row in 0..<rowsCount {
                    guard let item = metricAt(col: col, row: row, source: data) else { continue }
                    let rect = CGRect(
                        x: CGFloat(col) * (cellSize + cellSpacing),
                        y: CGFloat(row) * (cellSize + cellSpacing),
                        width: cellSize,
                        height: cellSize
                    )
                    let path = Path(roundedRect: rect, cornerRadius: 2.2)
                    let opacity = Self.heatmapOpacity(chars: item.charCount, maxChars: maxChars)
                    context.fill(path, with: .color(Color.white.opacity(opacity)))
                }
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                let step = cellSize + cellSpacing
                let col = Int(location.x / step)
                let row = Int(location.y / step)
                guard col >= 0, col < columnsCount, row >= 0, row < rowsCount,
                      let item = metricAt(col: col, row: row, source: data) else {
                    hoverSummary = nil
                    return
                }
                hoverSummary = "\(Self.shortDateString(item.date)) · \(item.charCount.formatted()) 字"
            case .ended:
                hoverSummary = nil
            }
        }
    }

    // MARK: - 模式 2：32 周柱状活跃图

    private func weeklyBarsCanvas(
        data: [DailyInputMetric],
        cellSize: CGFloat,
        gridHeight: CGFloat
    ) -> some View {
        let weeks = weeklyTotals(from: data)
        let maxWeekChars = max(1, weeks.map(\.chars).max() ?? 1)

        return Canvas { context, _ in
            for (col, week) in weeks.enumerated() {
                let x = CGFloat(col) * (cellSize + cellSpacing)
                // 背景暗轨
                let bgRect = CGRect(x: x, y: 0, width: cellSize, height: gridHeight)
                context.fill(
                    Path(roundedRect: bgRect, cornerRadius: 2.5),
                    with: .color(Color.white.opacity(0.04))
                )

                guard week.chars > 0 else { continue }
                let ratio = Double(week.chars) / Double(maxWeekChars)
                let barHeight = max(5, gridHeight * CGFloat(ratio))
                let barRect = CGRect(
                    x: x,
                    y: gridHeight - barHeight,
                    width: cellSize,
                    height: barHeight
                )
                let opacity = 0.30 + 0.65 * ratio
                context.fill(
                    Path(roundedRect: barRect, cornerRadius: 2.5),
                    with: .color(Color.white.opacity(opacity))
                )
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                let col = Int(location.x / (cellSize + cellSpacing))
                guard col >= 0, col < weeks.count else {
                    hoverSummary = nil
                    return
                }
                let week = weeks[col]
                hoverSummary = "\(Self.shortDateString(week.date))当周 · \(week.chars.formatted()) 字"
            case .ended:
                hoverSummary = nil
            }
        }
    }

    // MARK: - 模式 3：32 周累计增长曲线

    private func cumulativeCurveCanvas(
        data: [DailyInputMetric],
        width: CGFloat,
        cellSize: CGFloat,
        gridHeight: CGFloat
    ) -> some View {
        let weeks = weeklyTotals(from: data)
        var running = 0
        let cumulative: [(date: Date, total: Int)] = weeks.map { item in
            running += item.chars
            return (item.date, running)
        }
        let maxTotal = max(1, cumulative.last?.total ?? 1)

        return Canvas { context, _ in
            // 水平参考虚线
            for level in [0.25, 0.5, 0.75] {
                var guide = Path()
                let y = gridHeight * CGFloat(level)
                guide.move(to: CGPoint(x: 0, y: y))
                guide.addLine(to: CGPoint(x: width, y: y))
                context.stroke(guide, with: .color(Color.white.opacity(0.05)), lineWidth: 0.8)
            }

            guard cumulative.contains(where: { $0.total > 0 }) else { return }

            let points: [CGPoint] = cumulative.enumerated().map { idx, item in
                let x = CGFloat(idx) * (cellSize + cellSpacing) + cellSize * 0.5
                let ratio = CGFloat(item.total) / CGFloat(maxTotal)
                let y = gridHeight - max(2, (gridHeight - 6) * ratio) - 2
                return CGPoint(x: x, y: y)
            }

            guard let first = points.first, let last = points.last else { return }

            var linePath = Path()
            linePath.move(to: first)
            for pt in points.dropFirst() {
                linePath.addLine(to: pt)
            }

            var areaPath = linePath
            areaPath.addLine(to: CGPoint(x: last.x, y: gridHeight))
            areaPath.addLine(to: CGPoint(x: first.x, y: gridHeight))
            areaPath.closeSubpath()

            context.fill(
                areaPath,
                with: .linearGradient(
                    Gradient(colors: [MenuBarTheme.neonGreen.opacity(0.26), .clear]),
                    startPoint: CGPoint(x: width * 0.5, y: 0),
                    endPoint: CGPoint(x: width * 0.5, y: gridHeight)
                )
            )
            context.stroke(
                linePath,
                with: .color(MenuBarTheme.neonGreen),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                let col = Int(location.x / (cellSize + cellSpacing))
                guard col >= 0, col < cumulative.count else {
                    hoverSummary = nil
                    return
                }
                let item = cumulative[col]
                hoverSummary = "截至 \(Self.shortDateString(item.date)) · 累计 \(CompactCountFormatter.format(item.total)) 字"
            case .ended:
                hoverSummary = nil
            }
        }
    }

    // MARK: - 格式化与色彩映射辅助

    /// 原图同款 5 级冷银白阶梯亮度映射（在深黑曜石底上呈现清晰石墨暗格与银白亮格对比）
    private static func heatmapOpacity(chars: Int, maxChars: Int) -> Double {
        guard chars > 0 else { return 0.06 }
        let ratio = Double(chars) / Double(max(500, maxChars))
        if ratio < 0.20 {
            return 0.28
        } else if ratio < 0.45 {
            return 0.50
        } else if ratio < 0.72 {
            return 0.74
        } else {
            return 0.96
        }
    }

    private static func shortDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }
}
