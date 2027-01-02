import Cocoa
import SwiftUI

/// 菜单里的面板外壳：Liquid Glass 极光底纹 + 顶部 5 Tab 胶囊滑块（订阅 / API / 统计 / 网络 / 系统）。
/// 统一读取 `ReportStore` 快照，相对时间由叶子 `TimelineView` 每 30 秒刷新。
public struct DashboardView: View {
    @ObservedObject private var store: ReportStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public var report: ScanReport { store.report }
    public var actions: PanelActions

    static let panelWidth: CGFloat = 388
    static var maxContentHeight: CGFloat { max(300, (NSScreen.main?.visibleFrame.height ?? 900) - 170) }

    @AppStorage("vg.tab") private var tab: Int = 0
    @AppStorage("uiLanguage") private var uiLanguage = ""
    @AppStorage("latestVersion") private var latestVersion = ""
    @AppStorage("updateCheckEnabled") private var updateCheckOn = true

    @State private var expandedCards: Set<String> = []
    @State private var focusedPlatformID: String? = nil
    @State private var measuredHeight: CGFloat = 0
    @State private var drillDown: String? = nil
    @State private var showAllPlanSources = false
    @State private var backHovered = false
    @State private var autoCleanOn: Bool
    @State private var launchAtLoginOn: Bool
    @State private var notifyOn: Bool
    @State private var exitNotifyOn: Bool
    @State private var quietHoursOn: Bool
    @State private var quietStart: Int
    @State private var quietEnd: Int

    private var isDemo = false

    public init(store: ReportStore, settings: PanelSettings, actions: PanelActions) {
        Self.migrateTabSelection()
        self.store = store
        self.actions = actions
        _autoCleanOn = State(initialValue: settings.autoClean)
        _launchAtLoginOn = State(initialValue: settings.launchAtLogin)
        _notifyOn = State(initialValue: settings.thresholdNotify)
        _exitNotifyOn = State(initialValue: settings.exitChangeNotify)
        _quietHoursOn = State(initialValue: settings.quietHours)
        _quietStart = State(initialValue: settings.quietStart)
        _quietEnd = State(initialValue: settings.quietEnd)
    }

    /// 截图 / 预览用：只显示灌进来的演示数据，不触发真实扫描或网络探测。
    init(demo report: ScanReport, history: UsageHistory.Snapshot, network: NetworkSnapshot, drillDown: String? = nil) {
        self.init(
            store: ReportStore(report, network: network, history: history),
            settings: PanelSettings(autoClean: true, launchAtLogin: true),
            actions: PanelActions()
        )
        _drillDown = State(initialValue: drillDown)
        isDemo = true
    }

    /// 旧索引 2 是系统页；只迁移一次，之后用户主动选择统计页不会被改回去。
    static func migrateTabSelection(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: "vg.fiveTabsMigrated") else { return }
        if defaults.integer(forKey: "vg.tab") == 2 { defaults.set(4, forKey: "vg.tab") }
        defaults.set(true, forKey: "vg.fiveTabsMigrated")
    }

    private var currentNow: TimeInterval {
        isDemo ? (report.tokens.recentInteractions.first?.timestamp.advanced(by: 40) ?? Date().timeIntervalSince1970)
               : Date().timeIntervalSince1970
    }

    private func planCards(nowTS: TimeInterval) -> [DetectedLLMRuntime] {
        report.api.providers.filter(\.isSubscription).map { APIPresenter.upstreamCard($0, api: report.api, nowTS: nowTS) }
    }

    private func apiCards(nowTS: TimeInterval) -> [DetectedLLMRuntime] {
        report.api.providers.filter { !$0.isSubscription }.map { APIPresenter.upstreamCard($0, api: report.api, nowTS: nowTS) }
    }

    private func allCards(nowTS: TimeInterval) -> [DetectedLLMRuntime] {
        report.detectedLLMs + planCards(nowTS: nowTS) + apiCards(nowTS: nowTS)
    }

    private var backdropAccent: Color {
        let now = currentNow
        if let key = drillDown {
            let target = allCards(nowTS: now).first { $0.id == key }
            return VGPalette.brandAccent(for: target?.name ?? key)
        }
        switch tab {
        case 1:
            return Color(red: 0.26, green: 0.58, blue: 1.0)
        case 2:
            return Color(red: 0.19, green: 0.78, blue: 0.42)
        case 3:
            let trace = store.network.aiExits.filter { !$0.isGemini && !$0.ip.isEmpty && $0.error.isEmpty }
            let mismatched = Dictionary(grouping: trace, by: { "\($0.ip)|\($0.loc)" }).count > 1
            let leakWarn = store.network.leak.ipv6Blocked == false || store.network.leak.dnsVerdict == .domesticWarning
            return (mismatched || leakWarn) ? .orange : Color(red: 0.19, green: 0.80, blue: 0.46)
        case 4:
            switch report.aiMemory.pressure {
            case .critical: return .red
            case .warning: return .orange
            default: return Color(red: 0.28, green: 0.68, blue: 0.96)
            }
        default:
            let all = report.detectedLLMs + planCards(nowTS: now)
            if let focused = PlansTabView.resolvedFocusedPlatform(in: all, focusedID: focusedPlatformID, nowTS: now, history: store.history) {
                return VGPalette.brandAccent(for: focused.name)
            }
            return Color(red: 0.30, green: 0.64, blue: 1.0)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            topBar
            scrollableContent
            VGHairline()
            footerBar
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: Self.panelWidth)
        .background(VGGlassBackdrop(accent: backdropAccent))
        .background(keyboardShortcuts)
        .onChange(of: tab) { _, _ in actions.relayout() }
        .onChange(of: drillDown) { _, _ in actions.relayout() }
        .onChange(of: measuredHeight) { _, _ in actions.relayout() }
        .onChange(of: report.scannedAt) { _, _ in
            if let key = drillDown, !allCards(nowTS: currentNow).contains(where: { $0.id == key }) {
                drillDown = nil
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            if let key = drillDown {
                let target = allCards(nowTS: currentNow).first { $0.id == key }
                Button { closeDetail() } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left").font(.system(size: 9, weight: .semibold))
                        Text(L("返回", "Back")).font(.system(size: 10, weight: .medium))
                    }
                    .foregroundColor(.primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .frame(height: 22)
                    .background(Capsule().fill(Color.primary.opacity(backHovered ? 0.12 : 0.06)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(scheme == .dark ? 0.14 : 0.45), lineWidth: 0.5))
                    .contentShape(Capsule())
                }
                .buttonStyle(VGPressButtonStyle(scale: 0.96))
                .onHover { backHovered = $0 }
                .animation(reduceMotion ? nil : VGMotion.hover, value: backHovered)
                .accessibilityLabel(L("返回上一页", "Back"))

                if let target {
                    VGBrandBadge(name: target.name, size: 20)
                }

                Text(target?.name ?? key)
                    .font(VGTypography.title)
                    .lineLimit(1)
                if let tier = target?.tier, !tier.isEmpty {
                    VGNeutralTag(text: tier)
                }
                Spacer(minLength: 4)
            } else {
                VGSegmentedBar(
                    options: [
                        VGSegmentedOption(value: 0, label: L("订阅", "Plans")),
                        VGSegmentedOption(value: 1, label: "API"),
                        VGSegmentedOption(value: 2, label: L("统计", "Stats")),
                        VGSegmentedOption(value: 3, label: L("网络", "Net")),
                        VGSegmentedOption(value: 4, label: L("系统", "Mac")),
                    ],
                    selection: $tab,
                    equalWidth: true
                )
                .frame(maxWidth: .infinity)
                .help(L("也可触控板左右滑动或按 ⌘1–⌘5 切换", "Swipe left/right or press ⌘1–⌘5 to switch tabs"))
                .accessibilityLabel(L("切换面板标签", "Switch dashboard tab"))
            }

            refreshButton
        }
    }

    @ViewBuilder
    private var refreshButton: some View {
        let isNetworkTab = (drillDown == nil && tab == 3)
        let isStatsTab = (drillDown == nil && tab == 2)
        let isBusy = isNetworkTab ? store.network.isRefreshing : (isStatsTab ? store.history.isScanning : store.isScanning)
        RefreshButtonView(
            isBusy: isBusy,
            helpText: isNetworkTab
                ? L("立即重测网络（10 秒内最多一次，⌘R）", "Retest network now (at most once per 10s, ⌘R)")
                : L("重新扫描（⌘R）", "Rescan (⌘R)"),
            accessibilityText: isNetworkTab ? L("重新探测网络", "Retest network") : L("重新扫描", "Rescan"),
            action: triggerRefresh
        )
    }

    private var scrollableContent: some View {
        let contentWidth = Self.panelWidth - 28
        let resetKey = drillDown.map { "d:\($0)" } ?? "t:\(tab)"
        let panelHeight: CGFloat = measuredHeight > 0
            ? min(max(measuredHeight, 180), Self.maxContentHeight)
            : 260
        let isScrollable = measuredHeight > Self.maxContentHeight + 1
        return SwipeScroll(
            resetKey: resetKey,
            content: contentBody.frame(width: contentWidth, alignment: .leading),
            onSwipe: { step in
                guard drillDown == nil else { return }
                let next = max(0, min(4, tab + step))
                if next != tab { tab = next }
            },
            onHeight: { h in
                if abs(h - measuredHeight) > 1 { measuredHeight = h }
            }
        )
        .frame(width: contentWidth, height: panelHeight)
        .overlay(alignment: .bottom) {
            if isScrollable {
                LinearGradient(
                    colors: [.clear, VGPalette.canvasBottom(scheme).opacity(0.96)],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 26)
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if isDemo {
            routedView(nowTS: currentNow)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                routedView(nowTS: context.date.timeIntervalSince1970)
            }
        }
    }

    @ViewBuilder
    private func routedView(nowTS: TimeInterval) -> some View {
        ZStack(alignment: .topLeading) {
            if let key = drillDown, let llm = allCards(nowTS: nowTS).first(where: { $0.id == key }) {
                PlatformDetailView(llm: llm, nowTS: nowTS, history: store.history, cliUsage: report.cliUsage, isDemo: isDemo)
                    .padding(.bottom, 14)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
            } else {
                VStack(alignment: .leading, spacing: VGSpacing.sectionGap) {
                    switch tab {
                    case 1:
                        APITabView(
                            report: report,
                            history: store.history,
                            apiCards: apiCards(nowTS: nowTS),
                            planCards: planCards(nowTS: nowTS),
                            nowTS: nowTS,
                            expandedCards: $expandedCards,
                            actions: actions,
                            onOpenDetail: openDetail,
                            onLayoutChange: actions.relayout
                        )
                    case 2:
                        StatsTabView(snapshot: store.history)
                    case 3:
                        NetworkTabView(snapshot: store.network, nowTS: nowTS)
                    case 4:
                        SystemTabView(
                            report: report,
                            actions: actions,
                            isDemo: isDemo,
                            autoCleanOn: $autoCleanOn,
                            launchAtLoginOn: $launchAtLoginOn,
                            notifyOn: $notifyOn,
                            exitNotifyOn: $exitNotifyOn,
                            quietHoursOn: $quietHoursOn,
                            updateCheckOn: $updateCheckOn,
                            quietStart: $quietStart,
                            quietEnd: $quietEnd
                        )
                    default:
                        PlansTabView(
                            report: report,
                            history: store.history,
                            planCards: planCards(nowTS: nowTS),
                            nowTS: nowTS,
                            isDemo: isDemo,
                            focusedPlatformID: $focusedPlatformID,
                            expandedCards: $expandedCards,
                            showAllPlanSources: $showAllPlanSources,
                            onOpenDetail: openDetail,
                            onConnectQuota: { actions.setQuotaBridge($0, true) },
                            onConnectCLI: actions.connectCLI,
                            onLayoutChange: actions.relayout
                        )
                    }
                }
                .padding(.top, 2)
                .padding(.bottom, 14)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .move(edge: .leading).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity)
                ))
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            FooterQuitButton(title: L("退出 VibeGauge", "Quit VibeGauge"), action: actions.quit)

            Spacer()

            if updateCheckOn, UpdateChecker.isNewer(latestVersion, than: UpdateChecker.shared.current) {
                Link(destination: UpdateChecker.releasePage) {
                    Label(L("v\(latestVersion)", "v\(latestVersion)"), systemImage: "arrow.down.circle.fill")
                        .font(VGTypography.microSemibold)
                }
                .help(L("打开 GitHub 发布页下载新版本 v\(latestVersion)", "Open GitHub release page for v\(latestVersion)"))
            }

            VGSegmentedBar(
                options: [
                    VGSegmentedOption(value: "zh", label: "中"),
                    VGSegmentedOption(value: "en", label: "EN"),
                ],
                selection: Binding(
                    get: { uiLanguage.isEmpty ? (isChineseUI ? "zh" : "en") : uiLanguage },
                    set: { newLang in
                        uiLanguage = newLang
                        invalidateLanguageCache()
                        actions.rescan()
                        actions.relayout()
                    }
                ),
                compact: true,
                equalWidth: true
            )
            .frame(width: 58)
            .help("界面语言 / Language")
            .accessibilityLabel(L("切换界面语言", "Switch interface language"))
        }
    }

    private var keyboardShortcuts: some View {
        Group {
            Button("") { tab = 0; drillDown = nil }.keyboardShortcut("1", modifiers: .command)
            Button("") { tab = 1; drillDown = nil }.keyboardShortcut("2", modifiers: .command)
            Button("") { tab = 2; drillDown = nil }.keyboardShortcut("3", modifiers: .command)
            Button("") { tab = 3; drillDown = nil }.keyboardShortcut("4", modifiers: .command)
            Button("") { tab = 4; drillDown = nil }.keyboardShortcut("5", modifiers: .command)
            Button("") { triggerRefresh() }.keyboardShortcut("r", modifiers: .command)
            if drillDown != nil {
                Button("") { closeDetail(animated: false) }.keyboardShortcut(.cancelAction)
            }
        }
        .labelsHidden()
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func triggerRefresh() {
        if drillDown == nil && tab == 3 {
            actions.retestNetwork()
        } else if drillDown == nil && tab == 2 {
            actions.refreshStats()
        } else {
            actions.rescan()
        }
    }

    private func openDetail(_ llm: DetectedLLMRuntime) {
        if reduceMotion {
            drillDown = llm.id
        } else {
            withAnimation(VGMotion.navigation) { drillDown = llm.id }
        }
    }

    private func closeDetail(animated: Bool = true) {
        if reduceMotion || !animated {
            drillDown = nil
        } else {
            withAnimation(VGMotion.navigation) { drillDown = nil }
        }
    }
}

private struct FooterQuitButton: View {
    let title: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(hovered ? .primary : .secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : VGMotion.hover, value: hovered)
        .help("⌘Q")
    }
}

/// 独立刷新按钮子视图：隔离 hover 与旋转状态，避免触发整个 DashboardView 与 SwipeScroll 重建。
private struct RefreshButtonView: View {
    let isBusy: Bool
    let helpText: String
    let accessibilityText: String
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var spinTurns: Double = 0

    var body: some View {
        Button {
            if !reduceMotion {
                withAnimation(.easeOut(duration: 0.45)) { spinTurns += 1 }
            }
            action()
        } label: {
            Group {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(isHovered ? .primary : .secondary)
                        .rotationEffect(.degrees(spinTurns * 360))
                }
            }
            .frame(width: 22, height: 22)
            .background(
                Circle().fill(scheme == .dark ? Color.white.opacity(isHovered ? 0.12 : 0.05) : Color.black.opacity(isHovered ? 0.07 : 0.03))
            )
            .overlay(
                Circle().strokeBorder(Color.white.opacity(scheme == .dark ? 0.14 : 0.45), lineWidth: 0.5)
            )
            .contentShape(Circle())
        }
        .buttonStyle(VGPressButtonStyle(scale: 0.92))
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : VGMotion.hover, value: isHovered)
        .help(helpText)
        .accessibilityLabel(accessibilityText)
    }
}
