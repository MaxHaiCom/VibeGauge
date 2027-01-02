import Foundation
import SwiftUI

// MARK: - 统一设计 Token（01 Watch 多环 × 05 Liquid Glass 控制中心）

enum VGTypography {
    static let heroNumber = Font.system(size: 22, weight: .bold, design: .rounded)
    static let ringValue = Font.system(size: 22, weight: .bold, design: .rounded)
    static let kpi = Font.system(size: 18, weight: .bold, design: .rounded)
    static let title = Font.system(size: 13.5, weight: .bold)
    static let cardTitle = Font.system(size: 12, weight: .semibold)
    static let section = Font.system(size: 11, weight: .semibold)
    static let body = Font.system(size: 11, weight: .medium)
    static let caption = Font.system(size: 10.5, weight: .regular)
    static let captionMedium = Font.system(size: 10.5, weight: .medium)
    static let captionSemibold = Font.system(size: 10.5, weight: .semibold)
    static let micro = Font.system(size: 9.5, weight: .regular)
    static let microMedium = Font.system(size: 9.5, weight: .medium)
    static let microSemibold = Font.system(size: 9.5, weight: .semibold)
    static let microBold = Font.system(size: 9.5, weight: .bold)
    static let microMono = Font.system(size: 9.5, design: .monospaced)
    /// 仅限日历格、圆环标签与热力图刻度等紧凑数据标记
    static let tiny = Font.system(size: 8.5, weight: .regular)
}

enum VGMotion {
    static let press = Animation.easeOut(duration: 0.12)
    static let hover = Animation.easeOut(duration: 0.14)
    static let disclosure = Animation.easeOut(duration: 0.20)
    static let navigation = Animation.easeOut(duration: 0.18)
    static let meter = Animation.easeOut(duration: 0.26)
    static let segment = Animation.spring(response: 0.24, dampingFraction: 0.86)
    static let focus = Animation.spring(response: 0.28, dampingFraction: 0.84)
}

/// 统一按压回弹样式（尊重 Reduce Motion，避免无反馈死按钮）。
struct VGPressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.98
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1.0)
            .opacity(configuration.isPressed && reduceMotion ? 0.72 : 1.0)
            .animation(reduceMotion ? nil : VGMotion.press, value: configuration.isPressed)
    }
}

enum VGSpacing {
    static let cardPadding: CGFloat = 12
    static let cardRadius: CGFloat = 16
    static let innerRadius: CGFloat = 12
    static let sectionGap: CGFloat = 12
    static let gridGap: CGFloat = 9
}

/// 语义色板：通透 Liquid Glass 材质 + 柔和 Apple 语义渐变。
enum VGPalette {
    static func surfaceFill(_ scheme: ColorScheme, active: Bool = true, hovered: Bool = false) -> Color {
        if scheme == .dark {
            if hovered { return Color.white.opacity(active ? 0.14 : 0.085) }
            return active ? Color.white.opacity(0.085) : Color.white.opacity(0.045)
        }
        if hovered { return Color.white.opacity(0.95) }
        return active ? Color.white.opacity(0.84) : Color.white.opacity(0.62)
    }

    static func surfaceFillGradient(_ scheme: ColorScheme, active: Bool = true, hovered: Bool = false, tint: Color? = nil) -> LinearGradient {
        if let tint {
            if scheme == .dark {
                return LinearGradient(
                    colors: [
                        tint.opacity(hovered ? 0.26 : 0.20),
                        tint.opacity(hovered ? 0.12 : 0.08)
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            }
            return LinearGradient(
                colors: [
                    tint.opacity(hovered ? 0.19 : 0.13),
                    tint.opacity(hovered ? 0.10 : 0.06)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        if scheme == .dark {
            let top: Double = hovered ? (active ? 0.145 : 0.095) : (active ? 0.095 : 0.055)
            let bot: Double = hovered ? (active ? 0.075 : 0.05) : (active ? 0.045 : 0.025)
            return LinearGradient(
                colors: [Color.white.opacity(top), Color.white.opacity(bot)],
                startPoint: .top, endPoint: .bottom
            )
        }
        let top: Double = hovered ? 0.96 : (active ? 0.88 : 0.68)
        let bot: Double = hovered ? 0.88 : (active ? 0.78 : 0.56)
        return LinearGradient(
            colors: [Color.white.opacity(top), Color.white.opacity(bot)],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// 顶部镜面高光 + 底部微弱收边（Liquid Glass 核心质感）。
    static func surfaceBorderGradient(_ scheme: ColorScheme, hovered: Bool = false, tint: Color? = nil) -> LinearGradient {
        if let tint {
            return LinearGradient(
                colors: [
                    tint.opacity(scheme == .dark ? (hovered ? 0.50 : 0.38) : (hovered ? 0.42 : 0.32)),
                    tint.opacity(scheme == .dark ? (hovered ? 0.18 : 0.14) : 0.12)
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(hovered ? 0.34 : 0.26),
                    Color.white.opacity(hovered ? 0.13 : 0.09),
                    Color.white.opacity(hovered ? 0.07 : 0.035)
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [
                Color.white.opacity(0.95),
                Color.black.opacity(hovered ? 0.12 : 0.08)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }

    static func hairline(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.065)
    }

    static func neutralPillFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.055)
    }

    static func recessedFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.038)
    }

    static func canvasBottom(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.055, green: 0.062, blue: 0.082)
            : Color(red: 0.925, green: 0.940, blue: 0.968)
    }

    static func brandAccent(for name: String) -> Color {
        VGBrand.detect(from: name).accentColor
    }

    static func cardFill(_ scheme: ColorScheme) -> Color {
        surfaceFill(scheme)
    }

    static func innerCardFill(_ scheme: ColorScheme, active: Bool = true, hovered: Bool = false) -> Color {
        surfaceFill(scheme, active: active, hovered: hovered)
    }

    static func cardStroke(_ scheme: ColorScheme, hovered: Bool = false) -> Color {
        if scheme == .dark { return Color.white.opacity(hovered ? 0.28 : 0.14) }
        return Color.black.opacity(hovered ? 0.16 : 0.08)
    }

    static func quotaColor(_ pct: Int, scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        if pct >= 95 { return dark ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color(red: 0.84, green: 0.15, blue: 0.13) }
        if pct >= 80 { return dark ? Color(red: 1.0, green: 0.62, blue: 0.04) : Color(red: 0.80, green: 0.40, blue: 0.0) }
        if pct >= 55 { return dark ? Color(red: 0.99, green: 0.72, blue: 0.20) : Color(red: 0.72, green: 0.46, blue: 0.02) }
        return dark ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 0.12, green: 0.56, blue: 0.26)
    }

    static func quotaGradient(_ pct: Int, scheme: ColorScheme) -> LinearGradient {
        let dark = scheme == .dark
        if pct >= 95 {
            return LinearGradient(
                colors: dark
                    ? [Color(red: 1.0, green: 0.42, blue: 0.26), Color(red: 1.0, green: 0.22, blue: 0.32)]
                    : [Color(red: 0.90, green: 0.28, blue: 0.20), Color(red: 0.78, green: 0.12, blue: 0.22)],
                startPoint: .leading, endPoint: .trailing
            )
        }
        if pct >= 55 {
            return LinearGradient(
                colors: dark
                    ? [Color(red: 1.0, green: 0.66, blue: 0.08), Color(red: 1.0, green: 0.42, blue: 0.28)]
                    : [Color(red: 0.88, green: 0.50, blue: 0.05), Color(red: 0.82, green: 0.30, blue: 0.16)],
                startPoint: .leading, endPoint: .trailing
            )
        }
        return LinearGradient(
            colors: dark
                ? [Color(red: 0.19, green: 0.82, blue: 0.35), Color(red: 0.39, green: 0.82, blue: 1.0)]
                : [Color(red: 0.12, green: 0.60, blue: 0.28), Color(red: 0.08, green: 0.54, blue: 0.78)],
            startPoint: .leading, endPoint: .trailing
        )
    }

    static func memoryColor(freePct: Int, scheme: ColorScheme) -> Color {
        let usedPct = max(0, 100 - freePct)
        let dark = scheme == .dark
        if usedPct >= 93 { return dark ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color(red: 0.84, green: 0.15, blue: 0.13) }
        if usedPct >= 85 { return dark ? Color(red: 1.0, green: 0.62, blue: 0.04) : Color(red: 0.80, green: 0.40, blue: 0.0) }
        if usedPct >= 75 { return dark ? Color(red: 0.94, green: 0.80, blue: 0.22) : Color(red: 0.62, green: 0.46, blue: 0.0) }
        return dark ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 0.12, green: 0.56, blue: 0.26)
    }

    static func diskColor(usedPct: Double, scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        if usedPct >= 96 { return dark ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color(red: 0.84, green: 0.15, blue: 0.13) }
        if usedPct >= 90 { return dark ? Color(red: 1.0, green: 0.62, blue: 0.04) : Color(red: 0.80, green: 0.40, blue: 0.0) }
        return dark ? Color(red: 0.24, green: 0.66, blue: 1.0) : Color(red: 0.0, green: 0.44, blue: 0.88)
    }

    static func tierColor(_ tier: String) -> Color {
        if tier.contains("API") { return .blue }
        if tier.contains(L("本地", "Local")) { return .purple }
        if tier.isEmpty || tier.contains(L("未登录", "Not signed in")) { return .secondary }
        return .green
    }
}

// MARK: - 氛围底纹（纯净黑曜石 / 珍珠雾底板 + 单束聚焦平台联动氛围光）

struct VGGlassBackdrop: View {
    var accent: Color = Color(red: 0.30, green: 0.64, blue: 1.0)
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if scheme == .dark {
                LinearGradient(
                    colors: [
                        Color(red: 0.051, green: 0.063, blue: 0.090),
                        Color(red: 0.039, green: 0.047, blue: 0.067),
                        Color(red: 0.035, green: 0.043, blue: 0.059)
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [accent.opacity(0.18), .clear],
                    center: UnitPoint(x: 0.18, y: 0.08),
                    startRadius: 8, endRadius: 230
                )
                RadialGradient(
                    colors: [Color.white.opacity(0.035), .clear],
                    center: UnitPoint(x: 0.90, y: 0.06),
                    startRadius: 6, endRadius: 200
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.969, green: 0.973, blue: 0.988),
                        Color(red: 0.933, green: 0.945, blue: 0.969)
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [accent.opacity(0.11), .clear],
                    center: UnitPoint(x: 0.18, y: 0.08),
                    startRadius: 10, endRadius: 240
                )
            }
        }
        .animation(reduceMotion ? nil : VGMotion.focus, value: accent)
        .ignoresSafeArea()
    }
}

/// Apple Watch 表盘风格百分比数字：大号圆体数值 + 小号弱化 `%`。
struct VGPercentText: View {
    let pct: Int
    var awaiting: Bool = false
    var digitSize: CGFloat = 21
    var color: Color = .primary

    var body: some View {
        if awaiting {
            Text("—")
                .font(.system(size: digitSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.secondary)
                .lineLimit(1)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text("\(pct)")
                    .font(.system(size: digitSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundColor(color)
                Text("%")
                    .font(.system(size: max(10, digitSize * 0.52), weight: .semibold, design: .rounded))
                    .foregroundColor(color.opacity(0.68))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
    }
}

// MARK: - 品牌徽章 & Apple Watch 双同心环

struct VGBrandBadge: View {
    let name: String
    var size: CGFloat = 26
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let brand = VGBrand.detect(from: name)
        let colors = brand.medallionFill(scheme: scheme)
        let lightSurface = brand.usesLightMedallion(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            VGBrandMark(
                brand: brand,
                size: size * 0.62,
                tint: brand.medallionMarkTint(scheme: scheme),
                officialColor: brand.usesOfficialMultiColorMark
            )
        }
        .overlay(
            shape.strokeBorder(
                lightSurface
                    ? LinearGradient(colors: [Color.black.opacity(0.10), Color.black.opacity(0.06)], startPoint: .top, endPoint: .bottom)
                    : LinearGradient(colors: [Color.white.opacity(0.42), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom),
                lineWidth: 0.6
            )
        )
        .frame(width: size, height: size)
        .shadow(color: (lightSurface ? Color.black : (colors.first ?? .accentColor)).opacity(lightSurface ? 0.08 : 0.24), radius: 3, x: 0, y: 1.5)
    }
}

/// 融合式液态玻璃品牌勋章环：外环精密渐变进度弧（周/主）+ 光学呼吸缝 + 中央液态玻璃勋章（内嵌官方矢量 Logo）+ 贴边 5H 内沿弧。
struct VGDualRingGauge: View {
    let outerPct: Int
    let innerPct: Int?
    let outerColors: [Color]
    let innerColors: [Color]
    var size: CGFloat = 46
    var strokeWidth: CGFloat = 2.8
    var awaiting: Bool = false
    var brand: VGBrand? = nil
    var hasQuota: Bool = true
    var isLocalOnline: Bool = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let trackColor = scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07)
        let outerTrim = (!hasQuota || awaiting) ? 0.0 : max(outerPct > 0 ? 0.03 : 0, min(1.0, Double(outerPct) / 100.0))
        let medallionSize = max(24, size - (strokeWidth * 2 + 5.4))
        let innerTrim = (hasQuota && !awaiting) ? (innerPct.map { pct in max(pct > 0 ? 0.03 : 0, min(1.0, Double(pct) / 100.0)) } ?? 0) : 0
        let outerGradient = LinearGradient(colors: outerColors, startPoint: .topLeading, endPoint: .bottomTrailing)
        let innerGradient = LinearGradient(colors: innerColors, startPoint: .topLeading, endPoint: .bottomTrailing)

        ZStack {
            // 1. 外环精密底轨（无额度本地在线用极淡细轨，避免误读为 100% 打满）
            if hasQuota {
                Circle()
                    .stroke(trackColor, lineWidth: strokeWidth)
                if outerTrim > 0 {
                    Circle()
                        .trim(from: 0, to: outerTrim)
                        .stroke(outerGradient, style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: (outerColors.first ?? .accentColor).opacity(scheme == .dark ? 0.30 : 0.14), radius: 3.5, x: 0, y: 0.5)
                        .animation(reduceMotion ? nil : VGMotion.meter, value: outerTrim)
                }
            } else {
                Circle()
                    .stroke(
                        isLocalOnline
                            ? (scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09))
                            : trackColor.opacity(0.6),
                        lineWidth: 1.4
                    )
            }

            // 2. 中央液态玻璃品牌勋章 + 贴边 5H 内沿进度弧 + 大号官方矢量 Logo
            if let brand {
                ZStack(alignment: .bottomTrailing) {
                    ZStack {
                        let lightMedallion = brand.usesLightMedallion(scheme: scheme)
                        Circle()
                            .fill(LinearGradient(colors: brand.medallionFill(scheme: scheme), startPoint: .topLeading, endPoint: .bottomTrailing))
                            .shadow(
                                color: (lightMedallion ? Color.black : (brand.medallionFill(scheme: scheme).first ?? .black)).opacity(scheme == .dark ? 0.28 : 0.10),
                                radius: 4, x: 0, y: 1.5
                            )
                            .overlay(
                                Circle().strokeBorder(
                                    lightMedallion
                                        ? LinearGradient(colors: [Color.black.opacity(0.10), Color.black.opacity(0.06)], startPoint: .top, endPoint: .bottom)
                                        : LinearGradient(
                                            colors: [
                                                Color.white.opacity(scheme == .dark ? 0.34 : 0.80),
                                                Color.white.opacity(scheme == .dark ? 0.06 : 0.18)
                                            ],
                                            startPoint: .top, endPoint: .bottom
                                        ),
                                    lineWidth: 0.65
                                )
                            )

                        if innerPct != nil && hasQuota {
                            Circle()
                                .stroke(Color.white.opacity(scheme == .dark ? 0.12 : 0.18), lineWidth: 1.6)
                                .padding(-0.8)
                            if innerTrim > 0 {
                                Circle()
                                    .trim(from: 0, to: innerTrim)
                                    .stroke(innerGradient, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                                    .padding(-0.8)
                                    .rotationEffect(.degrees(-90))
                                    .shadow(color: (innerColors.first ?? .white).opacity(scheme == .dark ? 0.40 : 0.20), radius: 2, x: 0, y: 0)
                                    .animation(reduceMotion ? nil : VGMotion.meter, value: innerTrim)
                            }
                        }

                        VGBrandMark(
                            brand: brand,
                            size: max(15, medallionSize * 0.58),
                            tint: brand.medallionMarkTint(scheme: scheme),
                            gradient: brand.medallionMarkGradient,
                            officialColor: brand.usesOfficialMultiColorMark
                        )
                        .opacity(awaiting ? 0.50 : 0.98)
                    }
                    .frame(width: medallionSize, height: medallionSize)

                    if !hasQuota && isLocalOnline {
                        Circle()
                            .fill(Color(red: 0.19, green: 0.82, blue: 0.35))
                            .frame(width: 7.5, height: 7.5)
                            .overlay(
                                Circle().strokeBorder(
                                    scheme == .dark ? Color(red: 0.055, green: 0.065, blue: 0.095) : Color(red: 0.955, green: 0.962, blue: 0.982),
                                    lineWidth: 1.5
                                )
                            )
                            .offset(x: 1, y: 1)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .padding(strokeWidth / 2)
    }
}

// MARK: - 共享基础组件

struct PanelCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var padding: CGFloat = VGSpacing.cardPadding
    var spacing: CGFloat = 8
    var cornerRadius: CGFloat = VGSpacing.cardRadius
    var active: Bool = true
    var hovered: Bool = false
    var tint: Color? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: spacing) {
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(VGPalette.surfaceFillGradient(scheme, active: active, hovered: hovered, tint: tint)))
        .overlay(shape.strokeBorder(VGPalette.surfaceBorderGradient(scheme, hovered: hovered, tint: tint), lineWidth: 0.75))
        .shadow(
            color: Color.black.opacity(scheme == .dark ? (hovered ? 0.28 : 0.20) : (hovered ? 0.085 : 0.05)),
            radius: hovered ? 8 : (scheme == .dark ? 6 : 4),
            x: 0, y: hovered ? 3 : 2
        )
    }
}

/// 外部标题分组：标题落在玻璃磁贴外侧，彻底消灭卡中卡。
struct VGGroupSection<Trailing: View, Content: View>: View {
    let title: String
    var color: Color = .secondary
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    init(_ title: String, color: Color = .secondary,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() },
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.color = color
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(title)
                    .font(VGTypography.section)
                    .foregroundColor(color.opacity(0.92))
                Spacer(minLength: 4)
                trailing()
            }
            .padding(.horizontal, 4)

            content()
        }
    }
}

struct VGHairline: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Rectangle()
            .fill(VGPalette.hairline(scheme))
            .frame(height: 0.5)
    }
}

struct VGNeutralTag: View {
    let text: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(text)
            .font(.system(size: 8.5, weight: .medium))
            .foregroundColor(.secondary)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(VGPalette.neutralPillFill(scheme)))
            .overlay(Capsule().strokeBorder(VGPalette.hairline(scheme), lineWidth: 0.5))
            .lineLimit(1)
            .fixedSize()
    }
}

struct VGKeyValueRow: View {
    let label: String
    let value: String
    var mono: Bool = false
    var valueColor: Color = .primary
    var valueLineLimit: Int = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(VGTypography.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            Text(value)
                .font(mono ? VGTypography.microMono : VGTypography.captionMedium)
                .monospacedDigit()
                .foregroundColor(valueColor)
                .lineLimit(valueLineLimit)
                .truncationMode(.middle)
                .multilineTextAlignment(.trailing)
        }
        .help(value)
    }
}

struct VGSegmentedOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var id: Value { value }
}

/// 统一精致小按钮（20–21pt 高），替代各页面参差不齐的大胶囊/大描边按钮。
enum VGCompactButtonStyle {
    case neutral
    case accent
    case warning
    case destructive
    case ghost
}

struct VGCompactButton: View {
    let title: String
    var icon: String? = nil
    var style: VGCompactButtonStyle = .neutral
    var hoverDestructive: Bool = false
    var minWidth: CGFloat? = nil
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6.5, style: .continuous)
        let fg = foregroundColor
        let bg = backgroundColor
        let border = borderColor
        Button(action: action) {
            HStack(spacing: 3.5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 8.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 9.5, weight: style == .ghost ? .medium : .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .foregroundColor(fg)
            .padding(.horizontal, style == .ghost ? 5.5 : 7.5)
            .padding(.vertical, 3)
            .frame(minWidth: minWidth)
            .background(shape.fill(bg))
            .overlay(shape.strokeBorder(border, lineWidth: 0.6))
            .contentShape(shape)
        }
        .buttonStyle(VGPressButtonStyle(scale: 0.96))
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : VGMotion.hover, value: isHovered)
        .fixedSize()
    }

    private var foregroundColor: Color {
        switch style {
        case .neutral:
            return .primary.opacity(isHovered ? 1.0 : 0.90)
        case .accent:
            return scheme == .dark
                ? Color(red: 0.42, green: 0.74, blue: 1.0)
                : Color(red: 0.08, green: 0.44, blue: 0.84)
        case .warning:
            return scheme == .dark
                ? Color(red: 1.0, green: 0.68, blue: 0.24)
                : Color(red: 0.78, green: 0.36, blue: 0.0)
        case .destructive:
            return scheme == .dark
                ? Color(red: 1.0, green: 0.40, blue: 0.36)
                : Color(red: 0.82, green: 0.16, blue: 0.16)
        case .ghost:
            if hoverDestructive && isHovered {
                return scheme == .dark
                    ? Color(red: 1.0, green: 0.42, blue: 0.38)
                    : Color(red: 0.82, green: 0.16, blue: 0.16)
            }
            return isHovered ? .primary : .secondary
        }
    }

    private var backgroundColor: Color {
        switch style {
        case .neutral:
            if scheme == .dark { return Color.white.opacity(isHovered ? 0.16 : 0.09) }
            return Color.black.opacity(isHovered ? 0.09 : 0.05)
        case .accent:
            let base = scheme == .dark ? Color(red: 0.34, green: 0.68, blue: 1.0) : Color(red: 0.08, green: 0.44, blue: 0.84)
            return base.opacity(isHovered ? 0.20 : 0.12)
        case .warning:
            return Color.orange.opacity(isHovered ? 0.22 : 0.14)
        case .destructive:
            return Color.red.opacity(isHovered ? 0.22 : 0.14)
        case .ghost:
            if hoverDestructive && isHovered { return Color.red.opacity(scheme == .dark ? 0.14 : 0.09) }
            return scheme == .dark ? Color.white.opacity(isHovered ? 0.08 : 0) : Color.black.opacity(isHovered ? 0.05 : 0)
        }
    }

    private var borderColor: Color {
        switch style {
        case .neutral:
            return scheme == .dark
                ? Color.white.opacity(isHovered ? 0.22 : 0.12)
                : Color.black.opacity(isHovered ? 0.14 : 0.08)
        case .accent:
            let base = scheme == .dark ? Color(red: 0.34, green: 0.68, blue: 1.0) : Color(red: 0.08, green: 0.44, blue: 0.84)
            return base.opacity(isHovered ? 0.38 : 0.24)
        case .warning:
            return Color.orange.opacity(isHovered ? 0.40 : 0.26)
        case .destructive:
            return Color.red.opacity(isHovered ? 0.42 : 0.28)
        case .ghost:
            return .clear
        }
    }
}

/// 精致自定义开关（28×16pt），替代 macOS SwiftUI 默认 38×22pt 巨型灰块。
struct VGCompactSwitch: View {
    @Binding var isOn: Bool
    let label: String

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let trackColor: Color = isOn
            ? (scheme == .dark ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 0.14, green: 0.72, blue: 0.30))
            : (scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.13))
        let strokeColor: Color = isOn
            ? Color.white.opacity(scheme == .dark ? 0.14 : 0.18)
            : (scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08))

        Button {
            if reduceMotion {
                isOn.toggle()
            } else {
                withAnimation(VGMotion.segment) { isOn.toggle() }
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(trackColor)
                    .overlay(Capsule().strokeBorder(strokeColor, lineWidth: 0.5))
                    .frame(width: 28, height: 16)
                Circle()
                    .fill(Color.white)
                    .frame(width: 12, height: 12)
                    .shadow(color: Color.black.opacity(0.22), radius: 1.5, x: 0, y: 0.5)
                    .padding(.horizontal, 2)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? L("已开启", "On") : L("已关闭", "Off"))
        .accessibilityAddTraits(.isButton)
    }
}

/// Liquid Glass 胶囊分段控件：带顶部镜面高光与 `matchedGeometryEffect` 平滑滑块。
struct VGSegmentedBar<Value: Hashable>: View {
    let options: [VGSegmentedOption<Value>]
    @Binding var selection: Value
    var compact: Bool = false
    var ghost: Bool = false
    var equalWidth: Bool = true
    var onSelect: ((Value) -> Void)? = nil

    @Namespace private var thumbNS
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: ghost ? 2 : 1) {
            ForEach(options) { option in
                let selected = selection == option.value
                Button {
                    guard selection != option.value else { return }
                    if reduceMotion {
                        selection = option.value
                    } else {
                        withAnimation(VGMotion.segment) { selection = option.value }
                    }
                    onSelect?(option.value)
                } label: {
                    Text(option.label)
                        .font(compact
                              ? .system(size: 9, weight: selected ? .semibold : .medium)
                              : .system(size: 10.5, weight: selected ? .semibold : .medium))
                        .foregroundColor(selected ? .primary : .secondary.opacity(0.92))
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 5.5 : 7)
                        .padding(.vertical, compact ? 2 : 3.5)
                        .frame(maxWidth: equalWidth ? .infinity : nil)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(thumbGradient)
                                    .overlay(
                                        Capsule().strokeBorder(
                                            LinearGradient(
                                                colors: [Color.white.opacity(ghost ? 0.20 : (scheme == .dark ? 0.42 : 0.9)), Color.white.opacity(0.05)],
                                                startPoint: .top, endPoint: .bottom
                                            ),
                                            lineWidth: ghost ? 0 : 0.6
                                        )
                                    )
                                    .shadow(
                                        color: Color.black.opacity(ghost ? 0 : (scheme == .dark ? 0.26 : 0.10)),
                                        radius: 3, x: 0, y: 1
                                    )
                                    .matchedGeometryEffect(id: "thumb", in: thumbNS)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(ghost ? 0 : (compact ? 1.5 : 2))
        .background {
            if !ghost {
                Capsule()
                    .fill(scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055))
                    .overlay(
                        Capsule().strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(scheme == .dark ? 0.22 : 0.75), Color.white.opacity(0.04)],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 0.6
                        )
                    )
            }
        }
    }

    private var thumbGradient: LinearGradient {
        if ghost {
            let c = scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.09)
            return LinearGradient(colors: [c, c], startPoint: .top, endPoint: .bottom)
        }
        if scheme == .dark {
            return LinearGradient(
                colors: [Color.white.opacity(0.26), Color.white.opacity(0.15)],
                startPoint: .top, endPoint: .bottom
            )
        }
        return LinearGradient(colors: [Color.white, Color.white.opacity(0.95)], startPoint: .top, endPoint: .bottom)
    }
}

struct SectionHeader<Trailing: View>: View {
    let title: String
    var color: Color = .secondary
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, color: Color = .secondary, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.color = color
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(VGTypography.section)
                .foregroundColor(color)
            Spacer(minLength: 4)
            trailing()
        }
    }
}

/// 通用胶囊进度条（支持纯色或平滑渐变，尊重 Reduce Motion）
struct LinearMeterBar: View {
    var value: Double
    var color: Color
    var height: CGFloat = 5
    var minFillFraction: Double = 0.02
    var gradient: LinearGradient? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = max(0, min(1.0, value.isFinite ? value : 0))
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(scheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.075))
                if clamped > 0 {
                    let ratio = max(minFillFraction, clamped)
                    let width = max(height, geo.size.width * CGFloat(ratio))
                    if let gradient {
                        Capsule().fill(gradient).frame(width: width)
                    } else {
                        Capsule().fill(color).frame(width: width)
                    }
                }
            }
            .animation(reduceMotion ? nil : VGMotion.meter, value: clamped)
        }
        .frame(height: height)
    }
}

struct MiniProgressBar: View {
    var value: Double
    var color: Color = .green
    var width: CGFloat = 18
    var height: CGFloat = 3.5
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = max(0, min(1.0, value.isFinite ? value : 0))
        ZStack(alignment: .leading) {
            Capsule()
                .fill(scheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.08))
                .frame(width: width, height: height)
            if clamped > 0 {
                let safeRatio = max(0.04, clamped)
                Capsule()
                    .fill(color)
                    .frame(width: max(height, width * CGFloat(safeRatio)), height: height)
            }
        }
        .animation(reduceMotion ? nil : VGMotion.meter, value: clamped)
    }
}

struct StatusBadge: View {
    let text: String
    var color: Color
    var solid: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 8.5, weight: .semibold))
            .monospacedDigit()
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(solid ? color : color.opacity(0.16)))
            .overlay(
                Capsule().strokeBorder(solid ? Color.clear : color.opacity(0.22), lineWidth: 0.5)
            )
            .foregroundColor(solid ? .white : color)
            .lineLimit(1)
            .fixedSize()
    }
}

struct StatusDot: View {
    let color: Color
    var size: CGFloat = 5

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
    }
}

/// 独立呼吸圆点：仅在 `onAppear` 启动一次 `repeatForever`，并尊重 Reduce Motion，避免拍频抽搐。
struct PulsingDot: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        Circle()
            .fill(active ? Color.green : Color.secondary.opacity(0.4))
            .frame(width: 5, height: 5)
            .scaleEffect(active && !reduceMotion && expanded ? 1.28 : 0.9)
            .opacity(active && !reduceMotion && expanded ? 1.0 : (active ? 0.72 : 1.0))
            .onAppear {
                guard active, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                    expanded = true
                }
            }
            .onChange(of: active) { _, newValue in
                if newValue && !reduceMotion {
                    withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                        expanded = true
                    }
                } else {
                    expanded = false
                }
            }
    }
}

// MARK: - 共享 Store、Settings 与 Actions

/// 面板和后台扫描共用的最新快照：面板开着时跟着后台更新，展示和清理动作读同一版本。
public final class ReportStore: ObservableObject {
    @Published public var report: ScanReport
    @Published public var network: NetworkSnapshot
    @Published public var history: UsageHistory.Snapshot
    @Published public var isScanning: Bool = false

    public init(_ report: ScanReport,
                network: NetworkSnapshot = NetworkSnapshot(),
                history: UsageHistory.Snapshot = UsageHistory.Snapshot()) {
        self.report = report
        self.network = network
        self.history = history
    }
}

/// 面板能触发的动作（由 AppDelegate 注入；SwiftUI 视图自己关不了菜单，需要关的由闭包里 cancelTracking）
public struct PanelActions {
    public var cleanOrphans: ([OrphanProc]) -> Void = { _ in }
    public var cleanNPX: () -> Void = {}
    public var rescan: () -> Void = {}
    public var refreshStats: () -> Void = {}
    public var retestNetwork: () -> Void = {}
    public var setAutoClean: (Bool) -> Void = { _ in }
    public var setLaunchAtLogin: (Bool) -> Void = { _ in }
    public var setThresholdNotify: (Bool) -> Void = { _ in }
    public var setExitChangeNotify: (Bool) -> Void = { _ in }
    public var setQuietHours: (Bool) -> Void = { _ in }
    public var setQuietWindow: (Int, Int) -> Void = { _, _ in }
    public var installProxy: () -> Void = {}
    public var uninstallProxy: () -> Void = {}
    public var copyProxyPrefix: () -> Void = {}
    public var purgeLogs: ([DiskItem]) -> Void = { _ in }
    public var relayout: () -> Void = {}
    public var quit: () -> Void = {}
    public var setQuotaBridge: (String, Bool) -> Void = { _, _ in }
    public var setPendingHooks: (Bool) -> Void = { _ in }
    public var setCodexRemoteMerge: (Bool) -> Void = { _ in }
    public var addUsageKey: () -> Void = {}
    public var removeUsageKey: (String) -> Void = { _ in }
    public var connectCLI: (OfficialCLI) -> Void = { _ in }
    public init() {}
}

public struct PanelSettings {
    public var autoClean: Bool = false
    public var launchAtLogin: Bool = false
    public var thresholdNotify: Bool = true
    public var exitChangeNotify: Bool = true
    public var quietHours: Bool = false
    public var quietStart: Int = 23
    public var quietEnd: Int = 8
    public init(autoClean: Bool = false, launchAtLogin: Bool = false, thresholdNotify: Bool = true,
                exitChangeNotify: Bool = true, quietHours: Bool = false, quietStart: Int = 23, quietEnd: Int = 8) {
        self.autoClean = autoClean
        self.launchAtLogin = launchAtLogin
        self.thresholdNotify = thresholdNotify
        self.exitChangeNotify = exitChangeNotify
        self.quietHours = quietHours
        self.quietStart = quietStart
        self.quietEnd = quietEnd
    }
}
