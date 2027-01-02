import SwiftUI

struct PlansTabView: View {
    @Environment(\.colorScheme) private var scheme
    let report: ScanReport
    let history: UsageHistory.Snapshot
    let planCards: [DetectedLLMRuntime]
    let nowTS: TimeInterval
    let isDemo: Bool
    @Binding var focusedPlatformID: String?
    @Binding var expandedCards: Set<String>
    @Binding var showAllPlanSources: Bool
    let onOpenDetail: (DetectedLLMRuntime) -> Void
    let onConnectQuota: (String) -> Void
    let onConnectCLI: (OfficialCLI) -> Void
    var onLayoutChange: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showDetails: Bool = false
    @State private var selectedAccountByPlatform: [String: String] = [:]
    @State private var heroHovered = false
    @State private var advisorHovered = false
    @State private var detailsHovered = false
    @State private var copiedProjectID: String? = nil
    @State private var copyProjectTask: Task<Void, Never>? = nil

    private var allPlatforms: [DetectedLLMRuntime] { report.detectedLLMs + planCards }

    /// 顶栏圆环轨道优先展示带额度的平台；无额度平台（如 Ollama）在底部 dock 展示或不足 5 个时补位。
    static func ringPlatforms(from allPlatforms: [DetectedLLMRuntime]) -> [DetectedLLMRuntime] {
        let withQuota = allPlatforms.filter(\.hasQuota)
        if withQuota.isEmpty { return Array(allPlatforms.prefix(5)) }
        if withQuota.count >= 5 { return withQuota }
        let rest = allPlatforms.filter { !$0.hasQuota }
        return withQuota + rest.prefix(5 - withQuota.count)
    }

    static func resolvedFocusedPlatform(in allPlatforms: [DetectedLLMRuntime], focusedID: String?, nowTS: TimeInterval, history: UsageHistory.Snapshot) -> DetectedLLMRuntime? {
        if let id = focusedID, let match = allPlatforms.first(where: { $0.id == id }) {
            return match
        }
        let rings = ringPlatforms(from: allPlatforms)
        if let urgent = rings.first(where: { PlatformCardHelpers.shortBurnWarning(for: $0, nowTS: nowTS, history: history) != nil }) {
            return urgent
        }
        return rings.first ?? allPlatforms.first
    }

    private var ringPlatforms: [DetectedLLMRuntime] {
        Self.ringPlatforms(from: allPlatforms)
    }

    private var localOnlineRuntime: DetectedLLMRuntime? {
        allPlatforms.first { $0.isRunning && $0.tier.contains(L("本地", "Local")) }
    }

    private var advice: QuotaAdvice {
        QuotaAdvisor.advise(platforms: allPlatforms, now: nowTS, history: history)
    }

    private var focusedPlatform: DetectedLLMRuntime? {
        Self.resolvedFocusedPlatform(in: allPlatforms, focusedID: focusedPlatformID, nowTS: nowTS, history: history)
    }

    var body: some View {
        let activeCount = allPlatforms.filter(\.isRunning).count
        let currentTokens = report.tokens
        let currentInteractions = Array(currentTokens.recentInteractions.prefix(3))

        VStack(alignment: .leading, spacing: 11) {
            if allPlatforms.isEmpty {
                PanelCard {
                    HStack(spacing: 8) {
                        if report.scannedAt == 0 {
                            ProgressView().controlSize(.mini)
                            Text(L("正在扫描本地 AI 工具…", "Scanning local AI tools…"))
                        } else {
                            Image(systemName: "sparkles").foregroundColor(.secondary)
                            Text(L("暂未检测到本地 AI 编程工具", "No local AI coding tools detected yet"))
                        }
                    }
                    .font(VGTypography.caption)
                    .foregroundColor(.secondary)
                }
            } else {
                // Layer 1: Apple Watch 多环对比轨道
                ringRail
                // Layer 2: Liquid Glass 不对称 Bento 聚焦区
                if let focused = focusedPlatform {
                    bentoFocusGrid(focused: focused, activeCount: activeCount)
                }
            }

            // Layer 3: 底部紧凑 Dock（待处理/本地服务 + 今日上下文）
            compactDock(currentTokens: currentTokens)

            // 渐进披露抽屉：保持默认一屏清爽，完整会话/项目/官方 CLI 连接一键展开
            detailsToggleBar(currentTokens: currentTokens)
            if showDetails {
                expandedDetailsDrawer(currentTokens: currentTokens, currentInteractions: currentInteractions)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - Layer 1: 多环对比轨道

    private var ringRail: some View {
        let items = ringPlatforms
        let selectedID = focusedPlatform?.id
        return VStack(spacing: 6) {
            if items.count <= 5 {
                HStack(spacing: 6) {
                    ForEach(items) { llm in
                        ringSlot(llm: llm, isSelected: llm.id == selectedID)
                            .frame(maxWidth: .infinity)
                    }
                }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                    ForEach(items) { llm in
                        ringSlot(llm: llm, isSelected: llm.id == selectedID)
                    }
                }
            }
            HStack(spacing: 8) {
                HStack(spacing: 3.5) {
                    Circle().stroke(Color.secondary.opacity(0.65), lineWidth: 1.2).frame(width: 7, height: 7)
                    Text(L("外环 周/主", "Outer W/Main"))
                }
                HStack(spacing: 3.5) {
                    Circle().stroke(Color.secondary.opacity(0.45), lineWidth: 0.9).frame(width: 4.5, height: 4.5)
                    Text(L("徽章沿 5H", "Rim 5H"))
                }
                Text(L("· 点选聚焦", "· Tap to focus"))
                    .foregroundColor(.secondary.opacity(0.65))
            }
            .font(VGTypography.tiny)
            .foregroundColor(.secondary.opacity(0.86))
        }
    }

    private func ringSlot(llm: DetectedLLMRuntime, isSelected: Bool) -> some View {
        let outerWin = llm.sevenDay ?? llm.fiveHour ?? llm.monthly
        let innerWin: QuotaWindow? = (llm.sevenDay != nil && llm.fiveHour != nil) ? llm.fiveHour
            : (llm.sevenDay == nil && llm.monthly != nil ? llm.fiveHour : nil)
        let outerPct = outerWin?.effectivePct(now: nowTS) ?? 0
        let innerPct = innerWin?.effectivePct(now: nowTS)
        let hasWarning = PlatformCardHelpers.shortBurnWarning(for: llm, nowTS: nowTS, history: history) != nil
        let awaiting = outerWin?.trust(now: nowTS) == .awaiting

        let brand = VGBrand.detect(from: llm.name)
        let outerColors: [Color] = llm.hasQuota
            ? brand.ringOuterColors(scheme: scheme)
            : [Color.secondary.opacity(0.35), Color.secondary.opacity(0.25)]
        let innerColors: [Color] = brand.ringInnerColors(scheme: scheme)

        let pctColor: Color = {
            if !llm.hasQuota || awaiting { return .secondary.opacity(0.85) }
            if outerPct >= 95 { return scheme == .dark ? Color(red: 1.0, green: 0.36, blue: 0.30) : Color(red: 0.84, green: 0.16, blue: 0.14) }
            if hasWarning || outerPct >= 80 { return scheme == .dark ? Color(red: 1.0, green: 0.66, blue: 0.14) : Color(red: 0.80, green: 0.40, blue: 0.0) }
            return isSelected ? .primary : .secondary.opacity(0.90)
        }()

        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let accentRim: Color = brand.accentColor

        return Button {
            if reduceMotion {
                focusedPlatformID = llm.id
            } else {
                withAnimation(VGMotion.focus) { focusedPlatformID = llm.id }
            }
        } label: {
            VStack(spacing: 4) {
                VGDualRingGauge(
                    outerPct: outerPct,
                    innerPct: innerPct,
                    outerColors: outerColors,
                    innerColors: innerColors,
                    size: 46,
                    strokeWidth: 2.8,
                    awaiting: awaiting,
                    brand: brand,
                    hasQuota: llm.hasQuota,
                    isLocalOnline: !llm.hasQuota && llm.isRunning
                )
                Text(shortRingLabel(llm.name))
                    .font(.system(size: 9.5, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                Text(llm.hasQuota ? (awaiting ? "—" : "\(outerPct)%") : (llm.isRunning ? L("在线", "On") : "—"))
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(pctColor)
                    .lineLimit(1)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topTrailing) {
                if llm.accounts.count > 1 {
                    Text("×\(llm.accounts.count)")
                        .font(.system(size: 7.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(isSelected ? .primary : .secondary)
                        .padding(.horizontal, 3.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule().fill(scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.07))
                        )
                        .padding(.top, 4)
                        .padding(.trailing, 4)
                }
            }
            .background {
                if isSelected {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                accentRim.opacity(scheme == .dark ? 0.16 : 0.12),
                                scheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.92)
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                }
            }
            .overlay {
                if isSelected {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                accentRim.opacity(scheme == .dark ? 0.42 : 0.34),
                                Color.white.opacity(scheme == .dark ? 0.08 : 0.45)
                            ],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                }
            }
            .shadow(
                color: isSelected ? accentRim.opacity(scheme == .dark ? 0.18 : 0.10) : .clear,
                radius: 9, x: 0, y: 2
            )
            .contentShape(shape)
        }
        .buttonStyle(VGPressButtonStyle(scale: 0.94))
        .help(PlatformCardHelpers.cardTooltip(for: llm, nowTS: nowTS, history: history))
    }

    private func shortRingLabel(_ name: String) -> String {
        if name.contains("火山") { return "火山" }
        if name.lowercased().contains("volcano") { return "Ark" }
        if name.contains("阿里") { return "百炼" }
        return name.components(separatedBy: " ").first ?? name
    }

    // MARK: - Layer 2: 不对称 Liquid Glass Bento 聚焦区

    private func bentoFocusGrid(focused: DetectedLLMRuntime, activeCount: Int) -> some View {
        HStack(alignment: .top, spacing: VGSpacing.gridGap) {
            heroFocusTile(focused)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: VGSpacing.gridGap) {
                recommendationTile(activeCount: activeCount)
                    .frame(maxHeight: .infinity)
                systemMemoryTile(activeCount: activeCount)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 126)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func heroFocusTile(_ llm: DetectedLLMRuntime) -> some View {
        let canOpen = PlatformCardHelpers.canOpenDetail(llm)
        let activeAcct: AccountQuota? = {
            guard llm.accounts.count > 1 else { return nil }
            if let sid = selectedAccountByPlatform[llm.id], let hit = llm.accounts.first(where: { $0.id == sid }) {
                return hit
            }
            return llm.accounts.first(where: \.isActive) ?? llm.accounts.first
        }()
        let displayedLLM: DetectedLLMRuntime = {
            guard let acct = activeAcct else { return llm }
            var copy = llm
            copy.fiveHour = acct.fiveHour
            copy.sevenDay = acct.sevenDay
            copy.secondaryFiveHour = acct.secondaryFiveHour
            copy.secondarySevenDay = acct.secondarySevenDay
            return copy
        }()
        let subtitleParts: [String] = {
            if let acct = activeAcct {
                return [llm.tier, acct.label, llm.detail].filter { !$0.isEmpty }
            }
            return [llm.tier, llm.detail].filter { !$0.isEmpty }
        }()

        let cardContent = PanelCard(padding: 12, spacing: 10, active: llm.isRunning, hovered: heroHovered && canOpen) {
            HStack(spacing: 8) {
                VGBrandBadge(name: llm.name, size: 24)
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Text(llm.name)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        if !llm.quotaNote.isEmpty {
                            VGNeutralTag(text: L("估", "Est"))
                        }
                    }
                    Text(subtitleParts.joined(separator: " · "))
                        .font(VGTypography.micro)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 2)
                if canOpen {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary.opacity(heroHovered ? 0.95 : 0.5))
                        .offset(x: heroHovered && !reduceMotion ? 1.5 : 0)
                }
            }

            if displayedLLM.hasQuota {
                heroQuotaBody(displayedLLM)
                if llm.accounts.count > 1 {
                    accountSwitcherGrid(platformID: llm.id, accounts: llm.accounts, selectedID: activeAcct?.id)
                } else {
                    let chips = focusedSessions(for: llm)
                    if !chips.isEmpty {
                        HStack(spacing: 5) {
                            ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                                HStack(spacing: 4) {
                                    StatusDot(color: .green, size: 4.5)
                                    Text(chip.name)
                                        .font(VGTypography.tiny.weight(.medium))
                                        .foregroundColor(.primary.opacity(0.86))
                                        .lineLimit(1)
                                    if let pct = chip.pct {
                                        Text("\(pct)%")
                                            .font(VGTypography.tiny)
                                            .monospacedDigit()
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(VGPalette.recessedFill(scheme)))
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(llm.quotaSubtitle.isEmpty ? (llm.isRunning ? L("服务就绪", "Ready") : L("未启动", "Not running")) : llm.quotaSubtitle)
                        .font(VGTypography.captionMedium)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                    if !llm.connectTool.isEmpty {
                        VGCompactButton(
                            title: L("连接官方额度", "Connect quota"),
                            icon: "link",
                            style: .accent
                        ) {
                            onConnectQuota(llm.connectTool)
                        }
                    }
                }
                .padding(.vertical, 8)
            }

            Spacer(minLength: 0)

            heroFooter(displayedLLM)
        }
        .frame(maxHeight: .infinity)

        if canOpen {
            return AnyView(
                Button { onOpenDetail(llm) } label: { cardContent }
                    .buttonStyle(VGPressButtonStyle(scale: 0.985))
                    .onHover { heroHovered = $0 }
                    .animation(reduceMotion ? nil : VGMotion.hover, value: heroHovered)
                    .help(PlatformCardHelpers.cardTooltip(for: displayedLLM, nowTS: nowTS, history: history))
            )
        }
        return AnyView(cardContent)
    }

    private func accountSwitcherGrid(platformID: String, accounts: [AccountQuota], selectedID: String?) -> some View {
        let cols = [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)]
        return LazyVGrid(columns: cols, spacing: 5) {
            ForEach(accounts.prefix(6)) { acct in
                let isSel = acct.id == selectedID
                let pctText = acct.primaryPct(now: nowTS).map { "\($0)%" } ?? "—"
                let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                Button {
                    if reduceMotion {
                        selectedAccountByPlatform[platformID] = acct.id
                    } else {
                        withAnimation(VGMotion.segment) { selectedAccountByPlatform[platformID] = acct.id }
                    }
                } label: {
                    HStack(spacing: 4) {
                        StatusDot(color: acct.isActive ? .green : .secondary.opacity(0.4), size: 4.5)
                        Text(acct.label)
                            .font(.system(size: 8.5, weight: isSel ? .semibold : .medium))
                            .foregroundColor(isSel ? .primary : .secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 2)
                        Text(pctText)
                            .font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(isSel ? .primary : .secondary.opacity(0.85))
                            .fixedSize()
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                    .background(shape.fill(isSel
                        ? (scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.92))
                        : VGPalette.recessedFill(scheme)))
                    .overlay(shape.strokeBorder(isSel
                        ? VGBrand.detect(from: "Gemini").accentColor.opacity(0.48)
                        : Color.white.opacity(scheme == .dark ? 0.06 : 0.3), lineWidth: 0.6))
                    .contentShape(shape)
                }
                .buttonStyle(VGPressButtonStyle(scale: 0.96))
                .help("\(acct.maskedLabel)\(acct.isActive ? " · " + L("当前活跃", "Active") : "")")
            }
        }
    }

    @ViewBuilder
    private func heroQuotaBody(_ llm: DetectedLLMRuntime) -> some View {
        let hasThree = llm.fiveHour != nil && llm.sevenDay != nil && llm.monthly != nil
        if hasThree {
            HStack(spacing: 6) {
                if let fh = llm.fiveHour { recessedMiniMeter(label: "5H", win: fh, compact: true) }
                if let sd = llm.sevenDay { recessedMiniMeter(label: "W", win: sd, compact: true) }
                if let m = llm.monthly { recessedMiniMeter(label: "M", win: m, compact: true) }
            }
        } else if let fh = llm.fiveHour, let sd = llm.sevenDay {
            VStack(spacing: 6) {
                HStack(spacing: 7) {
                    recessedMiniMeter(label: "5H", win: fh, compact: false)
                    recessedMiniMeter(label: L("7 天", "7D"), win: sd, compact: false)
                }
                if llm.secondaryFiveHour != nil || llm.secondarySevenDay != nil {
                    let sp = PlatformCardHelpers.secondaryPoolDisplay(llm.secondaryPoolName)
                    HStack(spacing: 6) {
                        Text(sp).font(VGTypography.tiny.weight(.semibold)).foregroundColor(.secondary)
                        if let sf = llm.secondaryFiveHour {
                            Text("5H \(sf.effectivePct(now: nowTS))%").font(VGTypography.tiny).monospacedDigit().foregroundColor(.primary.opacity(0.85))
                        }
                        if let sw = llm.secondarySevenDay {
                            Text("W \(sw.effectivePct(now: nowTS))%").font(VGTypography.tiny).monospacedDigit().foregroundColor(.primary.opacity(0.85))
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(VGPalette.recessedFill(scheme)))
                }
            }
        } else if let only = llm.sevenDay ?? llm.fiveHour ?? llm.monthly {
            let lbl = llm.sevenDay != nil ? L("周窗口", "Weekly") : (llm.fiveHour != nil ? L("5 小时窗口", "5H window") : L("月窗口", "Monthly"))
            recessedMiniMeter(label: lbl, win: only, compact: false)
        }
    }

    private func focusedSessions(for llm: DetectedLLMRuntime) -> [(name: String, pct: Int?)] {
        let key = llm.name.lowercased()
        var out: [(name: String, pct: Int?)] = []
        var seen = Set<String>()
        for s in report.sessions {
            let tool = s.tool.lowercased()
            if tool.contains(key) || key.contains(tool) {
                let raw = (s.cwd as NSString).lastPathComponent
                let name = raw.isEmpty ? "~" : raw
                if seen.insert(name).inserted {
                    out.append((name, Fmt.pct(s.usedPct)))
                }
            }
            if out.count >= 2 { return out }
        }
        for s in llm.platformDetail.sessions {
            let raw = (s.cwd as NSString).lastPathComponent
            let name = raw.isEmpty ? "~" : raw
            if seen.insert(name).inserted {
                out.append((name, nil))
            }
            if out.count >= 2 { return out }
        }
        return out
    }

    private func recessedMiniMeter(label: String, win: QuotaWindow, compact: Bool) -> some View {
        let pct = win.effectivePct(now: nowTS)
        let awaiting = win.trust(now: nowTS) == .awaiting
        let resetShort: String? = {
            if win.isRolling, let r = win.resetsAt, r <= nowTS { return L("待刷", "sync") }
            return Fmt.countdown(to: win.resetsAt, now: nowTS)
        }()
        let hot = !awaiting && pct >= 55
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return VStack(alignment: .leading, spacing: compact ? 3 : 4) {
            HStack(spacing: 2) {
                Text(label)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 1)
                if !compact, let rs = resetShort {
                    Text(rs)
                        .font(.system(size: 8.5))
                        .monospacedDigit()
                        .foregroundColor(.secondary.opacity(0.78))
                        .lineLimit(1)
                }
            }
            VGPercentText(
                pct: pct,
                awaiting: awaiting,
                digitSize: compact ? 15 : 22,
                color: hot ? VGPalette.quotaColor(pct, scheme: scheme) : .primary
            )
            LinearMeterBar(
                value: awaiting ? 0 : Double(pct) / 100.0,
                color: VGPalette.quotaColor(pct, scheme: scheme),
                height: compact ? 4 : 5,
                gradient: VGPalette.quotaGradient(pct, scheme: scheme)
            )
        }
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, compact ? 7 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(VGPalette.recessedFill(scheme)))
        .overlay(shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.08 : 0.4), lineWidth: 0.5))
    }

    @ViewBuilder
    private func heroFooter(_ llm: DetectedLLMRuntime) -> some View {
        if let warn = PlatformCardHelpers.shortBurnWarning(for: llm, nowTS: nowTS, history: history) {
            let pillShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            HStack(spacing: 3.5) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 7.5, weight: .bold))
                Text(warn)
                    .font(.system(size: 9, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .foregroundColor(scheme == .dark ? Color(red: 1.0, green: 0.84, blue: 0.56) : Color(red: 0.72, green: 0.34, blue: 0.0))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(pillShape.fill(Color.orange.opacity(scheme == .dark ? 0.14 : 0.11)))
            .overlay(pillShape.strokeBorder(Color.orange.opacity(scheme == .dark ? 0.24 : 0.22), lineWidth: 0.55))
        } else if !llm.extraLine.isEmpty {
            Text(llm.extraLine.replacingOccurrences(of: "\n", with: " · "))
                .font(VGTypography.tiny)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        } else if let stale = PlatformCardHelpers.staleWarning(for: llm, nowTS: nowTS) {
            Text(stale)
                .font(VGTypography.tiny)
                .foregroundColor(.orange)
                .lineLimit(1)
        } else {
            let parts = PlatformCardHelpers.footerParts(for: llm, nowTS: nowTS)
            if !parts.resets.isEmpty {
                Text(parts.resets)
                    .font(VGTypography.tiny)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func recommendationTile(activeCount: Int) -> some View {
        let rec = advice.recommended
        let target: DetectedLLMRuntime? = rec.flatMap { r in
            allPlatforms.first { !$0.id.isEmpty && $0.id == r.platformID } ?? allPlatforms.first { $0.name == r.platform }
        }
        let canClick = target.map { PlatformCardHelpers.canOpenDetail($0) } ?? false
        let tintColor: Color = rec?.isLocalFallback == true
            ? Color(red: 0.62, green: 0.38, blue: 0.96)
            : Color(red: 0.19, green: 0.82, blue: 0.35)

        let card = PanelCard(padding: 11, spacing: 5, hovered: advisorHovered && canClick, tint: tintColor) {
            HStack(spacing: 3.5) {
                Image(systemName: rec?.isLocalFallback == true ? "desktopcomputer" : "sparkle")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(tintColor)
                Text(rec?.isLocalFallback == true ? L("本地兜底", "Try local") : L("推荐切换", "Prefer"))
                    .font(VGTypography.tiny.weight(.semibold))
                    .foregroundColor(scheme == .dark ? Color.white.opacity(0.82) : .secondary)
                Spacer(minLength: 2)
                if canClick {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundColor(.secondary.opacity(advisorHovered ? 0.9 : 0.45))
                        .offset(x: advisorHovered && !reduceMotion ? 1 : 0)
                }
            }
            Text(rec?.platform ?? L("\(activeCount) 活跃", "\(activeCount) active"))
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(rec.map { r in
                if r.isLocalFallback { return L("云端已吃紧", "Cloud tight") }
                if !r.accountLabel.isEmpty { return "\(r.accountLabel) · \(r.headroomPct)%" }
                return L("余量 \(r.headroomPct)%", "\(r.headroomPct)% left")
            } ?? L("各平台健康", "All steady"))
                .font(VGTypography.tiny)
                .monospacedDigit()
                .foregroundColor(scheme == .dark ? Color.white.opacity(0.78) : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let rec, !rec.isLocalFallback {
                LinearMeterBar(
                    value: Double(max(0, min(100, rec.headroomPct))) / 100.0,
                    color: tintColor,
                    height: 3.5,
                    gradient: LinearGradient(
                        colors: [tintColor, Color(red: 0.35, green: 0.86, blue: 0.72)],
                        startPoint: .leading, endPoint: .trailing
                    )
                )
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)

        if canClick, let target {
            Button { onOpenDetail(target) } label: { card }
                .buttonStyle(VGPressButtonStyle(scale: 0.96))
                .onHover { advisorHovered = $0 }
                .animation(reduceMotion ? nil : VGMotion.hover, value: advisorHovered)
                .help(L("查看 \(target.name) 额度详情", "View \(target.name) quota details"))
        } else {
            card
        }
    }

    private func systemMemoryTile(activeCount: Int) -> some View {
        let valid = report.totalMemoryGB > 0 && report.memoryFreeValid
        let freePct = report.freePercentage
        let usedFraction = valid ? max(0, min(1.0, 1.0 - Double(freePct) / 100.0)) : 0
        let barColor = valid ? VGPalette.memoryColor(freePct: freePct, scheme: scheme) : .secondary
        return PanelCard(padding: 11, spacing: 5) {
            Text(L("系统内存", "Memory"))
                .font(VGTypography.tiny.weight(.semibold))
                .foregroundColor(.secondary)
            VGPercentText(
                pct: freePct,
                awaiting: !valid,
                digitSize: 19,
                color: valid && freePct <= 15 ? barColor : .primary
            )
            LinearMeterBar(
                value: usedFraction,
                color: barColor,
                height: 4.5,
                gradient: valid && freePct > 25
                    ? LinearGradient(colors: [Color(red: 0.35, green: 0.78, blue: 1.0), Color(red: 0.24, green: 0.56, blue: 0.98)], startPoint: .leading, endPoint: .trailing)
                    : nil
            )
            Text(valid ? L("可用 · \(activeCount) 活跃", "free · \(activeCount) on") : L("读取中…", "Loading…"))
                .font(VGTypography.tiny)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Layer 3: 底部紧凑 Dock

    private func compactDock(currentTokens: TokenStats) -> some View {
        HStack(alignment: .top, spacing: VGSpacing.gridGap) {
            PanelCard(padding: 10, spacing: 3) {
                Text(L("待处理", "Pending"))
                    .font(VGTypography.tiny.weight(.semibold))
                    .foregroundColor(.secondary)
                if !report.pending.isEmpty {
                    let first = report.pending.sorted { ($0.kind == .permission ? 0 : 1, $0.since) < ($1.kind == .permission ? 0 : 1, $1.since) }.first!
                    HStack(spacing: 5) {
                        Text("\(report.pending.count)")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        StatusBadge(
                            text: first.kind == .permission ? L("需批准", "Approve") : L("待输入", "Input"),
                            color: first.kind == .permission ? .orange : .accentColor,
                            solid: false
                        )
                    }
                    let proj = (first.cwd as NSString).lastPathComponent
                    Text(proj.isEmpty ? "Claude Code" : proj)
                        .font(VGTypography.tiny)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(.green)
                        Text(L("全部正常", "All clear"))
                            .font(VGTypography.captionSemibold)
                    }
                    Text(localOnlineRuntime.map { L("\($0.name) 在线", "\($0.name) online") } ?? L("会话均正常运行", "Sessions running"))
                        .font(VGTypography.tiny)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 132)
            .frame(maxHeight: .infinity)

            PanelCard(padding: 10, spacing: 3) {
                let today = report.todayCombinedSummary
                Text(L("今日上下文 · \(today.calls) 次", "Today · \(today.calls) calls"))
                    .font(VGTypography.tiny.weight(.semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                HStack(alignment: .center, spacing: 5) {
                    Text(Fmt.tokens(today.ctx))
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    StatusBadge(
                        text: String(format: "%.1f%%", today.cacheHitRate),
                        color: today.cacheHitRate >= 80 ? .green : .secondary
                    )
                }
                HStack(spacing: 4) {
                    let breakdown = today.cliParts.count > 1
                        ? today.cliParts.prefix(2).map { "\($0.name) \(Fmt.tokens($0.ctx))" }.joined(separator: " · ")
                        : L("缓存命中", "Cache hit")
                    Text(breakdown)
                        .font(VGTypography.tiny)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if localOnlineRuntime != nil, !report.pending.isEmpty {
                        HStack(spacing: 3) {
                            StatusDot(color: .green, size: 4.5)
                            Text(L("本地", "Local")).font(VGTypography.tiny).foregroundColor(.green)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 渐进披露抽屉（完整保留会话、项目、CLI 连接、最近交互）

    private func detailsToggleBar(currentTokens: TokenStats) -> some View {
        let countText = [
            report.sessions.isEmpty ? nil : L("\(report.sessions.count) 会话", "\(report.sessions.count) sessions"),
            currentTokens.todayByProject.isEmpty ? nil : L("\(currentTokens.todayByProject.count) 项目", "\(currentTokens.todayByProject.count) projects")
        ].compactMap { $0 }.joined(separator: " · ")

        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            if reduceMotion {
                showDetails.toggle()
            } else {
                withAnimation(VGMotion.disclosure) { showDetails.toggle() }
            }
            onLayoutChange?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { onLayoutChange?() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.secondary)
                    .rotationEffect(.degrees(showDetails ? 90 : 0))
                Text(showDetails ? L("收起会话与明细", "Hide sessions & details") : L("会话与明细", "Sessions & details"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.primary.opacity(0.9))
                Spacer()
                if !countText.isEmpty {
                    Text(countText)
                        .font(VGTypography.micro)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(shape.fill(VGPalette.surfaceFill(scheme, active: false, hovered: detailsHovered)))
            .overlay(shape.strokeBorder(VGPalette.hairline(scheme).opacity(detailsHovered ? 1.5 : 0.9), lineWidth: 0.6))
            .contentShape(shape)
        }
        .buttonStyle(VGPressButtonStyle(scale: 0.99))
        .onHover { detailsHovered = $0 }
        .animation(reduceMotion ? nil : VGMotion.hover, value: detailsHovered)
    }

    private func expandedDetailsDrawer(currentTokens: TokenStats, currentInteractions: [InteractionRecord]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !report.pending.isEmpty || !report.sessions.isEmpty {
                PanelCard(spacing: 8) {
                    if !report.pending.isEmpty { pendingRows(report.pending) }
                    if !report.pending.isEmpty && !report.sessions.isEmpty { VGHairline() }
                    if !report.sessions.isEmpty { sessionRows(report.sessions) }
                }
            }

            if !currentTokens.todayByProject.isEmpty || !report.cliUsage.isEmpty || !currentInteractions.isEmpty {
                PanelCard(spacing: 8) {
                    if !currentTokens.todayByProject.isEmpty { projectRows(currentTokens.todayByProject) }
                    if !currentTokens.todayByProject.isEmpty && !report.cliUsage.isEmpty { VGHairline() }
                    if !report.cliUsage.isEmpty { cliUsageRows }
                    if (!currentTokens.todayByProject.isEmpty || !report.cliUsage.isEmpty) && !currentInteractions.isEmpty {
                        VGHairline()
                    }
                    if !currentInteractions.isEmpty { recentInteractionsSection(currentInteractions) }
                }
            }

            planSourceRows
        }
    }

    private var planSourceRows: some View {
        let shown = OfficialCLI.allCases.filter { c in
            isDemo ? c == .ark : (showAllPlanSources || cliRelevant(c))
        }
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(shown, id: \.self) { c in
                let st: OfficialQuota.CLIState = isDemo ? .notInstalled : (report.officialCLIStates[c] ?? (report.officialCLIBinaries.contains(c) ? .notConnected(L("还没读取", "Not read yet")) : .notInstalled))
                HStack(spacing: 6) {
                    StatusDot(color: st.isConnected ? .green : .secondary.opacity(0.35), size: 4.5)
                    Text(shortCLITitle(c))
                        .font(VGTypography.microMedium)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Text("· \(st.text(nowTS))")
                        .font(VGTypography.micro)
                        .foregroundColor(.secondary.opacity(0.75))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !st.isConnected {
                        Button { onConnectCLI(c) } label: {
                            Text(st == .notInstalled ? L("安装并登录", "Install") : L("登录", "Sign in"))
                                .font(VGTypography.microSemibold)
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(.accentColor)
                        .fixedSize()
                    }
                }
                .padding(.horizontal, 4)
            }
            if shown.count < OfficialCLI.allCases.count {
                Button { showAllPlanSources = true } label: {
                    Text(L("连接火山 / 阿里 Coding Plan 官方额度…", "Connect Volcengine / Alibaba official quota…"))
                        .font(VGTypography.micro)
                }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor.opacity(0.9))
                .padding(.horizontal, 4)
            }
        }
    }

    private func shortCLITitle(_ c: OfficialCLI) -> String {
        c == .ark ? L("火山方舟官方额度", "Volcengine Ark quota") : L("阿里云百炼官方额度", "Alibaba quota")
    }

    private func cliRelevant(_ c: OfficialCLI) -> Bool {
        if let st = report.officialCLIStates[c], case .connected = st { return true }
        if report.officialCLIBinaries.contains(c) { return true }
        return planCards.contains { $0.cardID.contains(c.provider) || $0.cardID.contains(c.host) || (c == .bailian && $0.cardID.contains("coding.dashscope")) }
    }

    private func pendingRows(_ items: [PendingSession]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items.sorted { ($0.kind == .permission ? 0 : 1, $0.since) < ($1.kind == .permission ? 0 : 1, $1.since) }) { p in
                HStack(spacing: 7) {
                    Image(systemName: p.kind == .permission ? "hand.raised.fill" : "ellipsis.bubble.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(p.kind == .permission ? .orange : .accentColor)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill((p.kind == .permission ? Color.orange : Color.accentColor).opacity(0.16)))
                    Text((p.cwd as NSString).lastPathComponent.isEmpty ? "Claude Code" : (p.cwd as NSString).lastPathComponent)
                        .font(VGTypography.captionSemibold)
                        .lineLimit(1)
                    Text(p.kind == .permission ? L("等你批准", "approval") + (p.tool.isEmpty ? "" : " · \(p.tool)") : L("等你输入", "input"))
                        .font(VGTypography.micro)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Fmt.agoShort(max(0, Int(nowTS - p.since))))
                        .font(VGTypography.micro)
                        .monospacedDigit()
                        .foregroundColor(nowTS - p.since > 300 ? .orange : .secondary)
                }
            }
        }
    }

    private func sessionRows(_ sessions: [SessionContext]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(sessions.prefix(6)) { s in
                let pct = Fmt.pct(s.usedPct)
                let color: Color = (pct ?? 0) >= 90 ? .red : (pct ?? 0) >= 80 ? .orange : .blue
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text((s.cwd as NSString).lastPathComponent.isEmpty ? "~" : (s.cwd as NSString).lastPathComponent)
                            .font(VGTypography.captionMedium)
                            .lineLimit(1)
                        Text(s.tool + (s.model.isEmpty ? "" : " · " + Fmt.modelDisplayName(s.model)))
                            .font(VGTypography.micro)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        MiniProgressBar(value: Double(pct ?? 0) / 100, color: color, width: 50, height: 4)
                        Text(pct.map { "\($0)%" } ?? "—")
                            .font(VGTypography.microBold)
                            .monospacedDigit()
                            .frame(width: 28, alignment: .trailing)
                        Text(s.window.map { $0 >= 1_000_000 ? "1M" : "\($0 / 1000)k" } ?? "")
                            .font(VGTypography.micro)
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(width: 28, alignment: .trailing)
                    }
                    if let last = s.compactions.last {
                        Text(L("今日压缩 \(s.compactions.count) 次 · \(Fmt.agoShort(max(0, Int(nowTS - last.at))))",
                               "compacted \(s.compactions.count)× · \(Fmt.agoShort(max(0, Int(nowTS - last.at))))")
                             + (last.pre != nil && last.post != nil ? " · \(Fmt.tokens(Int64(last.pre!))) → \(Fmt.tokens(Int64(last.post!)))" : ""))
                            .font(VGTypography.micro)
                            .monospacedDigit()
                            .foregroundColor(.secondary.opacity(0.8))
                    }
                }
                .opacity(nowTS - s.updatedAt > 1800 ? 0.65 : 1)
            }
        }
    }

    private func projectRows(_ projects: [ProjectUsage]) -> some View {
        let expanded = expandedCards.contains("__proj")
        let top = expanded ? Array(projects.prefix(8)) : Array(projects.prefix(3))
        let maxCtx = max(1, projects.first?.ctx ?? 1)
        return VStack(alignment: .leading, spacing: 4.5) {
            HStack {
                Text(L("按项目", "By project")).font(VGTypography.microSemibold).foregroundColor(.secondary)
                Spacer()
                if projects.count > 3 {
                    Button {
                        if reduceMotion {
                            toggleExpand("__proj")
                        } else {
                            withAnimation(VGMotion.disclosure) { toggleExpand("__proj") }
                        }
                        onLayoutChange?()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { onLayoutChange?() }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 7.5, weight: .bold))
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                            Text(expanded ? L("收起", "Collapse") : L("另 \(projects.count - 3) 个", "+\(projects.count - 3) more"))
                        }
                        .font(VGTypography.microMedium)
                        .foregroundColor(.accentColor)
                    }
                    .buttonStyle(VGPressButtonStyle(scale: 0.96))
                }
            }
            ForEach(top) { p in
                let isCopied = copiedProjectID == p.id
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(p.path, forType: .string)
                    copyProjectTask?.cancel()
                    withAnimation(VGMotion.press) { copiedProjectID = p.id }
                    copyProjectTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_300_000_000)
                        guard !Task.isCancelled else { return }
                        withAnimation(VGMotion.press) {
                            if copiedProjectID == p.id { copiedProjectID = nil }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(p.name)
                            .font(VGTypography.microMedium)
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .frame(width: 96, alignment: .leading)
                        MiniProgressBar(value: Double(p.ctx) / Double(maxCtx), color: .cyan.opacity(0.85), width: 46, height: 3.5)
                        Text(Fmt.tokens(p.ctx))
                            .font(VGTypography.micro)
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .fixedSize()
                        Spacer(minLength: 2)
                        if isCopied {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(.green)
                        } else {
                            Text(p.clis.joined(separator: "+"))
                                .font(VGTypography.micro)
                                .foregroundColor(.secondary.opacity(0.8))
                                .fixedSize()
                            Text(L("\(p.turns)轮", "\(p.turns)t"))
                                .font(VGTypography.micro)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                                .fixedSize()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(VGPressButtonStyle(scale: 0.99))
                .help(L("\(p.path)（点击复制路径）", "\(p.path) (click to copy path)"))
            }
        }
    }

    private var cliUsageRows: some View {
        VStack(alignment: .leading, spacing: 3.5) {
            ForEach(report.cliUsage) { u in
                HStack(spacing: 5) {
                    Text(u.name)
                        .font(VGTypography.microMedium)
                        .foregroundColor(.secondary)
                        .frame(width: 58, alignment: .leading)
                    if u.hasTokens {
                        Text([L("ctx \(Fmt.tokens(u.ctx))", "ctx \(Fmt.tokens(u.ctx))"),
                              L("out \(Fmt.tokens(u.out))", "out \(Fmt.tokens(u.out))"),
                              u.think > 0 ? L("think \(Fmt.tokens(u.think))", "think \(Fmt.tokens(u.think))") : ""]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .monospacedDigit()
                        Spacer(minLength: 2)
                        if u.ctx > 0 {
                            Text(String(format: "%.0f%%", u.cacheHitRate))
                                .foregroundColor(u.cacheHitRate >= 80 ? .green : .secondary)
                                .monospacedDigit()
                                .fixedSize()
                        }
                        Text(L("\(u.requests)次", "\(u.requests)"))
                            .monospacedDigit()
                            .fixedSize()
                    } else {
                        Text(u.turns > 0 ? L("\(u.turns) 轮 · \(u.note)", "\(u.turns) turns · \(u.note)") : u.note)
                            .foregroundColor(.secondary.opacity(0.8))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                    }
                }
                .font(VGTypography.micro)
                .foregroundColor(.secondary)
            }
        }
    }

    private func recentInteractionsSection(_ items: [InteractionRecord]) -> some View {
        let hasLive = items.contains { max(0, Int(nowTS - $0.timestamp)) < 120 }
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                HStack(spacing: 4) {
                    PulsingDot(active: hasLive)
                    Text(hasLive ? L("实时捕获", "Live") : L("最近交互", "Recent activity"))
                        .font(VGTypography.microSemibold)
                        .foregroundColor(hasLive ? .primary : .secondary)
                }
                Spacer()
                Text(L("最新 \(items.count) 轮", "Latest \(items.count)"))
                    .font(VGTypography.micro)
                    .foregroundColor(.secondary)
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                let secs = max(0, Int(nowTS - item.timestamp))
                let isLive = secs < 120
                let timeAgo = secs < 8 ? L("刚刚", "now") : Fmt.agoShort(secs)
                if idx > 0 { VGHairline() }
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 4) {
                            Text(Fmt.modelDisplayName(item.model))
                                .font(VGTypography.microSemibold)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Text(timeAgo)
                                .font(VGTypography.micro)
                                .monospacedDigit()
                                .foregroundColor(isLive ? .green : .secondary)
                        }
                        Text([L("ctx \(Fmt.tokens(Int64(item.contextTokens)))", "ctx \(Fmt.tokens(Int64(item.contextTokens)))"),
                              L("out \(Fmt.tokens(Int64(item.outputTokens)))", "out \(Fmt.tokens(Int64(item.outputTokens)))"),
                              item.thinkingTokens > 0 ? L("think \(Fmt.tokens(Int64(item.thinkingTokens)))", "think \(Fmt.tokens(Int64(item.thinkingTokens)))") : ""]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(VGTypography.micro)
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(String(format: "%.1f%%", item.cacheHitRate))
                        .font(VGTypography.microBold)
                        .monospacedDigit()
                        .foregroundColor(item.cacheHitRate >= 80 ? .green : .primary)
                        .fixedSize()
                }
                .padding(.vertical, 1)
            }
        }
    }

    private func toggleExpand(_ id: String) {
        if expandedCards.contains(id) { expandedCards.remove(id) } else { expandedCards.insert(id) }
    }
}
