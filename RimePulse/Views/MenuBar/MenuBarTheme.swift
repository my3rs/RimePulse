import AppKit
import SwiftUI

/// 菜单栏清透暗黑玻璃面板统一视觉令牌与窗口透明桥接
enum MenuBarTheme {
    /// 面板标准宽度（适配 3 列 Bento 卡片与 32 列周热力图）
    static let panelWidth: CGFloat = 456

    /// 荧光翡翠绿（主圆环进度色）
    static let neonGreen = Color(red: 0.10, green: 0.91, blue: 0.35)
    /// 珊瑚橙红（外环峰值/对比色）
    static let neonCoral = Color(red: 0.98, green: 0.34, blue: 0.24)
    /// 琥珀亮黄（外环活跃度色）
    static let neonAmber = Color(red: 0.98, green: 0.78, blue: 0.12)

    /// 占比色块条的 4 组通透宝石配色
    struct SharePalette {
        let topFill: Color
        let bottomFill: Color
        let topBorder: Color
        let bottomBorder: Color
        let dot: Color
    }

    static let sharePalettes: [SharePalette] = [
        // 皇家蓝
        SharePalette(
            topFill: Color(red: 0.22, green: 0.46, blue: 0.74).opacity(0.72),
            bottomFill: Color(red: 0.13, green: 0.29, blue: 0.50).opacity(0.56),
            topBorder: Color(red: 0.50, green: 0.78, blue: 1.00).opacity(0.66),
            bottomBorder: Color(red: 0.28, green: 0.52, blue: 0.80).opacity(0.26),
            dot: Color(red: 0.34, green: 0.66, blue: 1.00)
        ),
        // 古铜琥珀
        SharePalette(
            topFill: Color(red: 0.62, green: 0.42, blue: 0.20).opacity(0.72),
            bottomFill: Color(red: 0.42, green: 0.27, blue: 0.12).opacity(0.56),
            topBorder: Color(red: 0.96, green: 0.72, blue: 0.38).opacity(0.64),
            bottomBorder: Color(red: 0.68, green: 0.46, blue: 0.20).opacity(0.26),
            dot: Color(red: 0.96, green: 0.66, blue: 0.22)
        ),
        // 暗夜紫晶
        SharePalette(
            topFill: Color(red: 0.48, green: 0.24, blue: 0.74).opacity(0.74),
            bottomFill: Color(red: 0.34, green: 0.15, blue: 0.54).opacity(0.58),
            topBorder: Color(red: 0.78, green: 0.52, blue: 1.00).opacity(0.64),
            bottomBorder: Color(red: 0.52, green: 0.28, blue: 0.78).opacity(0.26),
            dot: Color(red: 0.74, green: 0.46, blue: 1.00)
        ),
        // 翡翠深绿
        SharePalette(
            topFill: Color(red: 0.16, green: 0.48, blue: 0.31).opacity(0.72),
            bottomFill: Color(red: 0.10, green: 0.33, blue: 0.20).opacity(0.56),
            topBorder: Color(red: 0.38, green: 0.88, blue: 0.58).opacity(0.60),
            bottomBorder: Color(red: 0.18, green: 0.54, blue: 0.34).opacity(0.26),
            dot: Color(red: 0.26, green: 0.84, blue: 0.50)
        )
    ]
}

// MARK: - 自定义纯净暗色背后毛玻璃视图（无四周白光晕、无白雾提亮）

/// 专属标识的 NSVisualEffectView 子类，防止窗口清理器误隐藏业务自身的毛玻璃背景层
final class RimePulseBackdropVisualEffectView: NSVisualEffectView {}

/// 使用 AppKit 原生 9-slice `maskImage` 实现圆角背后模糊：
/// - 彻底避开 `NSGlassEffectView`（`.glassEffect`）自带的四周白色菲涅尔内发光光晕与全局白雾散射
/// - 彻底避开 SwiftUI `clipShape` 离屏裁剪导致的 `behindWindow` 失效问题
/// - 采用 `.darkAqua` + `.fullScreenUI`（QuickTime 悬浮暗黑玻璃材质），黑位纯净通透不发雾
struct BehindWindowSmokedBlurView: NSViewRepresentable {
    let cornerRadius: CGFloat
    let blurOpacity: Double

    func makeNSView(context: Context) -> RimePulseBackdropVisualEffectView {
        let view = RimePulseBackdropVisualEffectView()
        view.material = .fullScreenUI
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.maskImage = Self.makeRoundedMaskImage(radius: cornerRadius)
        view.alphaValue = CGFloat(blurOpacity)
        return view
    }

    func updateNSView(_ nsView: RimePulseBackdropVisualEffectView, context: Context) {
        if nsView.material != .fullScreenUI { nsView.material = .fullScreenUI }
        if nsView.blendingMode != .behindWindow { nsView.blendingMode = .behindWindow }
        if nsView.state != .active { nsView.state = .active }
        if nsView.appearance?.name != .darkAqua {
            nsView.appearance = NSAppearance(named: .darkAqua)
        }
        let targetAlpha = CGFloat(blurOpacity)
        if abs(nsView.alphaValue - targetAlpha) > 0.005 {
            nsView.alphaValue = targetAlpha
        }
    }

    /// 构建可九宫格拉伸的最小圆角遮罩图（官方推荐做法，不影响 WindowServer 背后窗口实时采样）
    fileprivate static func makeRoundedMaskImage(radius: CGFloat) -> NSImage {
        let edgeLength = radius * 2.0 + 2.0
        let size = NSSize(width: edgeLength, height: edgeLength)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.clear.setFill()
            rect.fill()
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

// MARK: - AppKit 窗口透明化与宿主默认背景清理桥接

/// 挂载在 MenuBarContentView 最外层：清理 MenuBarExtra(.window) 默认系统背景与白边光晕层
struct MenuBarWindowGlassConfigurator: NSViewRepresentable {
    let isGlassPanel: Bool
    let translucency: Double
    @Binding var hostBackdropKind: HostBackdropKind

    enum HostBackdropKind: Equatable {
        case none
        case hostBlur
    }

    func makeNSView(context: Context) -> ConfiguratorNSView {
        let view = ConfiguratorNSView()
        view.onBackdropDetected = { kind in
            if hostBackdropKind != kind {
                DispatchQueue.main.async {
                    hostBackdropKind = kind
                }
            }
        }
        view.isGlassPanel = isGlassPanel
        view.translucency = translucency
        return view
    }

    func updateNSView(_ nsView: ConfiguratorNSView, context: Context) {
        nsView.isGlassPanel = isGlassPanel
        nsView.translucency = translucency
        nsView.applyWindowConfiguration()
    }

    final class ConfiguratorNSView: NSView {
        var isGlassPanel: Bool = true
        var translucency: Double = 0.62
        var onBackdropDetected: ((HostBackdropKind) -> Void)?

        private struct SavedVEVState {
            weak var view: NSVisualEffectView?
            let material: NSVisualEffectView.Material
            let blendingMode: NSVisualEffectView.BlendingMode
            let state: NSVisualEffectView.State
            let appearance: NSAppearance?
            let alphaValue: CGFloat
        }

        private struct WeakViewRef {
            weak var view: NSView?
        }

        private var modifiedVEVs: [SavedVEVState] = []
        private var hiddenBackgroundViews: [WeakViewRef] = []
        private var lastReportedKind: HostBackdropKind?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyWindowConfiguration()
            DispatchQueue.main.async { [weak self] in
                self?.applyWindowConfiguration()
            }
        }

        override func layout() {
            super.layout()
            applyWindowConfiguration()
        }

        func applyWindowConfiguration() {
            guard let window else { return }

            if isGlassPanel {
                if window.isOpaque { window.isOpaque = false }
                if window.backgroundColor != .clear { window.backgroundColor = .clear }
                if window.appearance?.name != .darkAqua {
                    window.appearance = NSAppearance(named: .darkAqua)
                }

                let clampedT = min(0.88, max(0.15, translucency))
                let targetBlurAlpha = CGFloat(min(1.0, max(0.42, 1.16 - clampedT * 0.65)))
                var detectedKind: HostBackdropKind = .none

                var cursor: NSView? = superview
                while let current = cursor {
                    if current.layer?.backgroundColor != nil && current.layer?.backgroundColor != NSColor.clear.cgColor {
                        current.layer?.backgroundColor = NSColor.clear.cgColor
                    }

                    if let vev = current as? NSVisualEffectView, !(vev is RimePulseBackdropVisualEffectView) {
                        saveVEVIfNeeded(vev)
                        if vev.material != .fullScreenUI { vev.material = .fullScreenUI }
                        if vev.blendingMode != .behindWindow { vev.blendingMode = .behindWindow }
                        if vev.state != .active { vev.state = .active }
                        if vev.appearance?.name != .darkAqua {
                            vev.appearance = NSAppearance(named: .darkAqua)
                        }
                        if abs(vev.alphaValue - targetBlurAlpha) > 0.005 {
                            vev.alphaValue = targetBlurAlpha
                        }
                        detectedKind = .hostBlur
                    }
                    cursor = current.superview
                }

                // 隐藏窗口自带的任何系统 Background / Glass 光晕兄弟层，同时严格保护我们自己的 RimePulseBackdropVisualEffectView
                if let scanRoot = window.contentView?.superview ?? window.contentView {
                    hideSystemBackgroundViews(in: scanRoot)
                }

                reportKindIfNeeded(detectedKind)
            } else {
                if window.appearance != nil { window.appearance = nil }
                for saved in modifiedVEVs {
                    if let vev = saved.view {
                        vev.material = saved.material
                        vev.blendingMode = saved.blendingMode
                        vev.state = saved.state
                        vev.appearance = saved.appearance
                        vev.alphaValue = saved.alphaValue
                    }
                }
                modifiedVEVs.removeAll()

                for ref in hiddenBackgroundViews {
                    ref.view?.isHidden = false
                }
                hiddenBackgroundViews.removeAll()
                reportKindIfNeeded(.none)
            }
        }

        private func reportKindIfNeeded(_ kind: HostBackdropKind) {
            guard lastReportedKind != kind else { return }
            lastReportedKind = kind
            onBackdropDetected?(kind)
        }

        private func saveVEVIfNeeded(_ vev: NSVisualEffectView) {
            guard !modifiedVEVs.contains(where: { $0.view === vev }) else { return }
            modifiedVEVs.append(
                SavedVEVState(
                    view: vev,
                    material: vev.material,
                    blendingMode: vev.blendingMode,
                    state: vev.state,
                    appearance: vev.appearance,
                    alphaValue: vev.alphaValue
                )
            )
        }

        private func containsOwnBackdropView(_ view: NSView) -> Bool {
            if view is RimePulseBackdropVisualEffectView { return true }
            return view.subviews.contains { containsOwnBackdropView($0) }
        }

        private func hideSystemBackgroundViews(in container: NSView) {
            for subview in container.subviews {
                guard subview !== self else { continue }
                if containsOwnBackdropView(subview) {
                    continue
                }
                if self.isDescendant(of: subview) {
                    hideSystemBackgroundViews(in: subview)
                    continue
                }

                let typeName = String(describing: type(of: subview))
                if subview is NSVisualEffectView
                    || typeName.contains("Background")
                    || typeName.contains("Glass")
                    || typeName.contains("Backdrop") {
                    if !subview.isHidden {
                        subview.isHidden = true
                        hiddenBackgroundViews.append(WeakViewRef(view: subview))
                    }
                }
            }
        }
    }
}

// MARK: - 无白雾、无白边光晕的清透暗色玻璃修饰器

extension View {
    /// 按需清除 SwiftUI macOS 15+ 默认的不透明窗口容器背景
    @ViewBuilder
    func applyMenuBarContainerBackground(isGlassPanel: Bool) -> some View {
        if #available(macOS 15.0, *), isGlassPanel {
            self.containerBackground(.clear, for: .window)
        } else {
            self
        }
    }

    /// 面板根级清透暗黑玻璃表面：
    /// - 摒弃 `.glassEffect`（彻底消除四周 35pt 白色内发光光晕与全局白雾散射）
    /// - 使用 `maskImage` 圆角化的 `.fullScreenUI`（`.darkAqua`）背后毛玻璃 + 纯净冷黑茶色滤光片，黑位纯粹、透光干净
    @ViewBuilder
    func menuBarRootGlassSurface(
        hostKind: MenuBarWindowGlassConfigurator.HostBackdropKind,
        translucency: Double
    ) -> some View {
        let clampedT = min(0.88, max(0.15, translucency))
        // 随通透度滑块同步联动毛玻璃层自身浓度与暗黑茶色滤光片浓度
        let blurOpacity = min(1.0, max(0.40, 1.16 - clampedT * 0.66))
        let darkFilmOpacity = (1.0 - clampedT) * 0.64
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        self
            .background(
                ZStack {
                    if hostKind == .none {
                        BehindWindowSmokedBlurView(
                            cornerRadius: 18,
                            blurOpacity: blurOpacity
                        )
                    }

                    // 纯净零灰雾冷黑茶色玻璃滤光层（绝不掺白，保证深邃纯粹）
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.024, green: 0.027, blue: 0.040).opacity(darkFilmOpacity * 0.92),
                                Color(red: 0.016, green: 0.018, blue: 0.028).opacity(darkFilmOpacity * 1.08)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            )
            .overlay(
                // 仅保留 1pt 极细深银玻璃刀锋描边，四周绝无泛白光晕
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.15),
                            Color.white.opacity(0.05)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
    }

    /// 顶部主导航胶囊样式：仅选中项浮起高光，未选中项保持通透深邃
    func menuBarNavPillStyle(isSelected: Bool, isHovered: Bool = false) -> some View {
        self
            .background(
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: isSelected
                                ? [Color.white.opacity(0.19), Color.white.opacity(0.11)]
                                : [
                                    Color.white.opacity(isHovered ? 0.09 : 0.04),
                                    Color.white.opacity(isHovered ? 0.05 : 0.02)
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: isSelected
                                ? [Color.white.opacity(0.26), Color.white.opacity(0.08)]
                                : [Color.white.opacity(0.07), Color.white.opacity(0.03)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: isSelected ? 0.85 : 0.6
                    )
            )
            .shadow(color: .black.opacity(isSelected ? 0.25 : 0), radius: 4, y: 2)
    }

    /// 顶栏与底栏圆形通透玻璃按钮样式
    func menuBarCircleGlass(isHovered: Bool = false) -> some View {
        self
            .background(
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isHovered ? 0.19 : 0.10),
                                Color.white.opacity(isHovered ? 0.10 : 0.05)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isHovered ? 0.28 : 0.16),
                                Color.white.opacity(0.05)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
            )
    }
}

// MARK: - 清透纯黑茶色 Bento 卡片与控件组件

/// 清透黑晶 Bento 卡片：去除发白渐变雾感，仅用 24% 纯黑茶色底 + 0.8pt 精细高光描边拉开干净层次
struct MenuBarGlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 12
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(
                shape.fill(Color.black.opacity(0.24))
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.12),
                            Color.white.opacity(0.035)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.8
                )
            )
            .shadow(color: .black.opacity(0.20), radius: 5, y: 2)
    }
}

/// 顶栏与底栏通用的圆形图标按钮
struct MenuBarCircleIconButton: View {
    let systemImage: String
    var isSpinning: Bool = false
    var isActive: Bool = false
    var helpText: String = ""
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isActive ? MenuBarTheme.neonGreen : Color.white.opacity(isHovered ? 0.98 : 0.82))
                .rotationEffect(.degrees(isSpinning ? 360 : 0))
                .animation(
                    isSpinning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
                    value: isSpinning
                )
                .frame(width: 26, height: 26)
                .menuBarCircleGlass(isHovered: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(helpText)
    }
}

/// 极简无噪点分段胶囊切换器
struct MenuBarPillPicker<Option: Identifiable & Equatable>: View {
    let options: [Option]
    @Binding var selection: Option
    let titleProvider: (Option) -> String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selection = option
                    }
                } label: {
                    Text(titleProvider(option))
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(Color.white.opacity(isSelected ? 0.98 : 0.52))
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: isSelected
                                            ? [Color.white.opacity(0.18), Color.white.opacity(0.11)]
                                            : [Color.white.opacity(0.035), Color.white.opacity(0.02)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    Color.white.opacity(isSelected ? 0.19 : 0.0),
                                    lineWidth: 0.75
                                )
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}
