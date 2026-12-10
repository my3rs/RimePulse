import SwiftUI

/// 基础霓虹圆环绘制组件（带柔和同色发光与圆头线帽）
struct NeonRingArc: View {
    let progress: Double
    let color: Color
    var diameter: CGFloat = 60
    var lineWidth: CGFloat = 6

    private var clamped: Double {
        min(1.0, max(0.0, progress))
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.085), lineWidth: lineWidth)

            if clamped > 0.005 {
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(
                        color,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(color: color.opacity(0.36), radius: 4.5)
            }
        }
        .frame(width: diameter, height: diameter)
    }
}

/// 卡片形态 1：单环进度 Bento 卡（支持右上角绿色状态徽章）
struct SingleRingBentoCard: View {
    let title: String
    var badgeText: String? = nil
    let progress: Double
    var valueText: String? = nil
    let caption: String
    var ringColor: Color = MenuBarTheme.neonGreen

    private var displayCenterText: String {
        valueText ?? "\(Int(round(min(1.0, max(0.0, progress)) * 100)))%"
    }

    var body: some View {
        MenuBarGlassCard {
            VStack(spacing: 8) {
                cardHeader(title: title, badgeText: badgeText)

                Spacer(minLength: 0)

                ZStack {
                    NeonRingArc(
                        progress: progress,
                        color: ringColor,
                        diameter: 58,
                        lineWidth: 6
                    )
                    Text(displayCenterText)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }

                Spacer(minLength: 0)

                Text(caption)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .lineLimit(1)
            }
            .frame(height: 112)
        }
    }
}

/// 卡片形态 2：左右并排双环 Bento 卡（对标中/英文分通道命中率）
struct DualRingBentoCard: View {
    let title: String
    let leftProgress: Double
    let leftLabel: String
    let rightProgress: Double
    let rightLabel: String

    var body: some View {
        MenuBarGlassCard {
            VStack(spacing: 6) {
                cardHeader(title: title, badgeText: nil)

                Spacer(minLength: 0)

                HStack(spacing: 12) {
                    miniRingColumn(progress: leftProgress, label: leftLabel)
                    miniRingColumn(progress: rightProgress, label: rightLabel)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(height: 112)
        }
    }

    private func miniRingColumn(progress: Double, label: String) -> some View {
        let percent = Int(round(min(1.0, max(0.0, progress)) * 100))
        return VStack(spacing: 6) {
            ZStack {
                NeonRingArc(
                    progress: progress,
                    color: MenuBarTheme.neonGreen,
                    diameter: 46,
                    lineWidth: 5
                )
                Text("\(percent)%")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }

            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.48))
                .lineLimit(1)
        }
    }
}

/// 卡片形态 3：同心内外双轨环 Bento 卡（配底部空心圆环 + 实心圆点图例）
struct ConcentricRingBentoCard: View {
    let title: String
    let innerProgress: Double
    let innerLabel: String
    var innerColor: Color = MenuBarTheme.neonGreen
    let outerProgress: Double
    let outerLabel: String
    let outerColor: Color

    private var innerPercentText: String {
        "\(Int(round(min(1.0, max(0.0, innerProgress)) * 100)))%"
    }

    var body: some View {
        MenuBarGlassCard {
            VStack(spacing: 8) {
                cardHeader(title: title, badgeText: nil)

                Spacer(minLength: 0)

                ZStack {
                    NeonRingArc(
                        progress: outerProgress,
                        color: outerColor,
                        diameter: 60,
                        lineWidth: 4.5
                    )
                    NeonRingArc(
                        progress: innerProgress,
                        color: innerColor,
                        diameter: 45,
                        lineWidth: 4.8
                    )
                    Text(innerPercentText)
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }

                Spacer(minLength: 0)

                // 空心圆环代表外轨，实心圆点代表内轨
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Circle()
                            .strokeBorder(outerColor, lineWidth: 1.6)
                            .frame(width: 6, height: 6)
                        Text(outerLabel)
                    }
                    HStack(spacing: 4) {
                        Circle()
                            .fill(innerColor)
                            .frame(width: 5.5, height: 5.5)
                        Text(innerLabel)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.50))
                .lineLimit(1)
            }
            .frame(height: 112)
        }
    }
}

/// 卡片形态 4：大字号核心数值 Bento 卡（对标大号紧凑数字 + 单位 + 底部说明）
struct BigMetricBentoCard: View {
    let title: String
    let valueText: String
    let unitText: String
    let caption: String

    var body: some View {
        MenuBarGlassCard {
            VStack(spacing: 8) {
                cardHeader(title: title, badgeText: nil)

                Spacer(minLength: 0)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(valueText)
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    if !unitText.isEmpty {
                        Text(unitText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }
                }
                .frame(maxWidth: .infinity)

                Spacer(minLength: 0)

                Text(caption)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .lineLimit(1)
            }
            .frame(height: 112)
        }
    }
}

/// 卡片顶部标题行（带可选的深绿荧光胶囊徽章）
@ViewBuilder
private func cardHeader(title: String, badgeText: String?) -> some View {
    HStack(spacing: 4) {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.92))
            .lineLimit(1)

        Spacer(minLength: 2)

        if let badgeText {
            Text(badgeText)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(red: 0.36, green: 0.95, blue: 0.54))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(
                    Capsule()
                        .fill(Color(red: 0.10, green: 0.28, blue: 0.17))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            Color(red: 0.25, green: 0.78, blue: 0.42).opacity(0.45),
                            lineWidth: 0.8
                        )
                )
        }
    }
}
