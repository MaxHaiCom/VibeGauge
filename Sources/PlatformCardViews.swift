import SwiftUI

struct PlatformCardView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let llm: DetectedLLMRuntime
    let nowTS: TimeInterval
    let history: UsageHistory.Snapshot
    let isExpanded: Bool
    let canOpenDetail: Bool
    let onToggleExpand: () -> Void
    let onOpenDetail: () -> Void
    let onConnectQuota: (String) -> Void
    var onLayoutChange: (() -> Void)? = nil
    @State private var isHovered = false

    private var activeHover: Bool { isHovered && canOpenDetail }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: VGSpacing.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            if canOpenDetail {
                Button(action: onOpenDetail) {
                    mainContent
                }
                .buttonStyle(VGPressButtonStyle(scale: 0.985))
                .accessibilityLabel(cardAccessibilityLabel)
            } else {
                mainContent
            }

            if !llm.hasQuota, !llm.connectTool.isEmpty {
                VGCompactButton(
                    title: L("连接额度", "Connect"),
                    icon: "link",
                    style: .accent
                ) {
                    onConnectQuota(llm.connectTool)
                }
                .help(L("让 VibeGauge 读取官方下发给状态栏的额度：原状态栏照常显示，配置自动备份，可在「系统 → 设置」断开",
                        "Reads the official quota your CLI hands to its status line. Your status line stays the same, settings are backed up, and you can disconnect under Mac → Settings."))
            }

            subQuotaRows
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(VGPalette.surfaceFillGradient(scheme, active: llm.isRunning, hovered: activeHover)))
        .overlay(shape.strokeBorder(VGPalette.surfaceBorderGradient(scheme, hovered: activeHover), lineWidth: 0.75))
        .shadow(
            color: Color.black.opacity(scheme == .dark ? (activeHover ? 0.28 : 0.20) : (activeHover ? 0.085 : 0.05)),
            radius: activeHover ? 7 : 5,
            x: 0, y: activeHover ? 3 : 2
        )
        .animation(reduceMotion ? nil : VGMotion.hover, value: isHovered)
        .onHover { inside in isHovered = inside }
        .help(PlatformCardHelpers.cardTooltip(for: llm, nowTS: nowTS, history: history))
    }

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            cardHeader
            if llm.hasQuota {
                VStack(alignment: .leading, spacing: 6) {
                    if let fh = llm.fiveHour { QuotaMeterRow(label: "5H", win: fh, nowTS: nowTS) }
                    if let sd = llm.sevenDay { QuotaMeterRow(label: "W", win: sd, nowTS: nowTS) }
                    if let m = llm.monthly { QuotaMeterRow(label: "M", win: m, nowTS: nowTS) }
                }
                compactAlertFooter
            } else if isAPIKeyCard {
                apiKeyBody
            } else {
                Text(llm.quotaSubtitle.isEmpty ? (llm.isRunning ? L("服务就绪", "Ready") : L("未启动", "Not running")) : llm.quotaSubtitle)
                    .font(VGTypography.micro)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !isAPIKeyCard {
                if !llm.extraLine.isEmpty {
                    Text(llm.extraLine)
                        .font(VGTypography.micro)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if !llm.extraLine2.isEmpty {
                    Text(llm.extraLine2)
                        .font(VGTypography.micro)
                        .foregroundColor(llm.extraLine2.contains(L("错", "errors")) ? .orange : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }

    private var isAPIKeyCard: Bool {
        llm.tier == "API Key" || llm.quotaSubtitle.hasPrefix(L("余额 ", "Balance "))
    }

    private var apiKeyBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            let balanceVal = llm.quotaSubtitle
                .replacingOccurrences(of: "余额 ", with: "")
                .replacingOccurrences(of: "Balance ", with: "")
            Text(balanceVal)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            if !llm.extraLine.isEmpty {
                let firstPart = llm.extraLine.components(separatedBy: " · ").first ?? llm.extraLine
                Text(compactModelSummary(firstPart))
                    .font(VGTypography.micro)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if !llm.extraLine2.isEmpty {
                Text(llm.extraLine2)
                    .font(VGTypography.micro)
                    .monospacedDigit()
                    .foregroundColor(llm.extraLine2.contains(L("错", "errors")) ? .orange : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func compactModelSummary(_ raw: String) -> String {
        let items = raw.components(separatedBy: " / ")
            .map { Fmt.modelDisplayName($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
        guard let first = items.first else { return raw }
        guard items.count > 1 else { return first }
        let prefix = first.split(separator: "-").first.map { "\($0)-" } ?? ""
        let compacted = [first] + items.dropFirst().map { item in
            if !prefix.isEmpty && item.lowercased().hasPrefix(prefix.lowercased()) {
                return String(item.dropFirst(prefix.count))
            }
            return item
        }
        return compacted.joined(separator: " · ")
    }

    private var cardAccessibilityLabel: String {
        var parts = [llm.name]
        if !llm.tier.isEmpty { parts.append(llm.tier) }
        if !llm.detail.isEmpty { parts.append(llm.detail) }
        return parts.joined(separator: ", ")
    }

    private var cardHeader: some View {
        HStack(spacing: 6) {
            VGBrandBadge(name: llm.name, size: 20)
            VStack(alignment: .leading, spacing: 0.5) {
                Text(llm.name)
                    .font(VGTypography.cardTitle)
                    .foregroundColor((llm.isRunning || isAPIKeyCard) ? .primary : .secondary.opacity(0.92))
                    .lineLimit(1)
                if llm.detail != "0 会话" && llm.detail != "0 sessions" && !llm.detail.isEmpty {
                    Text(llm.detail)
                        .font(VGTypography.tiny)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 2)
            if canOpenDetail {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(.secondary.opacity(activeHover ? 0.9 : 0.45))
                    .offset(x: activeHover && !reduceMotion ? 1.5 : 0)
            }
        }
    }

    @ViewBuilder
    private var compactAlertFooter: some View {
        if let warn = PlatformCardHelpers.shortBurnWarning(for: llm, nowTS: nowTS, history: history) {
            HStack(spacing: 3) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundColor(.orange)
                Text(warn)
                    .font(VGTypography.microMedium)
                    .monospacedDigit()
                    .foregroundColor(.orange)
                    .lineLimit(1)
            }
        } else if let stale = PlatformCardHelpers.staleWarning(for: llm, nowTS: nowTS) {
            Text(stale)
                .font(VGTypography.micro)
                .monospacedDigit()
                .foregroundColor(.orange.opacity(0.9))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var subQuotaRows: some View {
        if !llm.subQuotas.isEmpty {
            let sorted = llm.subQuotas.sorted { $0.window.effectivePct(now: nowTS) > $1.window.effectivePct(now: nowTS) }
            let shown = isExpanded ? sorted : Array(sorted.prefix(3))
            VStack(alignment: .leading, spacing: 3) {
                ForEach(shown) { q in
                    let pct = q.window.effectivePct(now: nowTS)
                    let color = VGPalette.quotaColor(pct, scheme: scheme)
                    HStack(spacing: 4) {
                        Text(q.name)
                            .font(VGTypography.micro)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        MiniProgressBar(value: Double(pct) / 100.0, color: color, width: 22, height: 3.5)
                        Text(q.window.trust(now: nowTS) == .awaiting ? "—" : "\(pct)%")
                            .font(VGTypography.microBold)
                            .monospacedDigit()
                            .foregroundColor(pct >= 80 ? color : .primary)
                            .fixedSize()
                    }
                }
                if sorted.count > 3 {
                    Button {
                        if reduceMotion {
                            onToggleExpand()
                        } else {
                            withAnimation(VGMotion.disclosure) { onToggleExpand() }
                        }
                        onLayoutChange?()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 7.5, weight: .bold))
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            Text(isExpanded ? L("收起", "Collapse") : L("另 \(sorted.count - 3) 个", "+\(sorted.count - 3) more"))
                        }
                        .font(VGTypography.microMedium)
                        .foregroundColor(.accentColor)
                    }
                    .buttonStyle(VGPressButtonStyle(scale: 0.96))
                }
            }
            .padding(.top, 2)
        }
    }
}

/// 卡片内满宽进度条指标行：`标签 · 倒计时` 左对齐，加粗百分比右对齐，下方满宽 `4.5pt` 渐变胶囊条。
private struct QuotaMeterRow: View {
    let label: String
    let win: QuotaWindow
    let nowTS: TimeInterval
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pct = win.effectivePct(now: nowTS)
        let awaiting = win.trust(now: nowTS) == .awaiting
        let color = VGPalette.quotaColor(pct, scheme: scheme)
        let resetShort: String? = {
            if win.isRolling, let r = win.resetsAt, r <= nowTS { return L("待刷新", "sync") }
            return Fmt.countdown(to: win.resetsAt, now: nowTS)
        }()
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                HStack(spacing: 3) {
                    Text(label)
                        .font(VGTypography.microSemibold)
                        .foregroundColor(.secondary)
                    if let rs = resetShort {
                        Text("· \(rs)")
                            .font(VGTypography.micro)
                            .monospacedDigit()
                            .foregroundColor(.secondary.opacity(0.78))
                            .lineLimit(1)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 3)
                Text(awaiting ? "—" : "\(pct)%")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(!awaiting && pct >= 80 ? color : .primary)
                    .fixedSize()
            }
            LinearMeterBar(
                value: awaiting ? 0 : Double(pct) / 100.0,
                color: color,
                height: 4.5,
                gradient: VGPalette.quotaGradient(pct, scheme: scheme)
            )
        }
    }
}

enum PlatformCardHelpers {
    static func secondaryPoolDisplay(_ name: String) -> String {
        name == "三方" ? L("三方", "3P") : name
    }

    static func canOpenDetail(_ llm: DetectedLLMRuntime) -> Bool {
        llm.hasQuota || !llm.platformDetail.rows.isEmpty || !llm.platformDetail.sessions.isEmpty
    }

    static func staleWarning(for llm: DetectedLLMRuntime, nowTS: TimeInterval) -> String? {
        let sp = secondaryPoolDisplay(llm.secondaryPoolName)
        var stale: [String] = []
        if let a = [llm.fiveHour, llm.sevenDay, llm.monthly].compactMap({ $0?.ageSeconds(now: nowTS) }).max(), a > 300 {
            stale.append(L("记录于 \(Fmt.agoShort(a))", "recorded \(Fmt.agoShort(a))"))
        }
        if let a = [llm.secondaryFiveHour, llm.secondarySevenDay].compactMap({ $0?.ageSeconds(now: nowTS) }).max(), a > 300 {
            stale.append(L("\(sp) 记录于 \(Fmt.agoShort(a))", "\(sp) \(Fmt.agoShort(a))"))
        }
        return stale.isEmpty ? nil : stale.joined(separator: " · ")
    }

    static func shortBurnWarning(for llm: DetectedLLMRuntime, nowTS: TimeInterval, history: UsageHistory.Snapshot) -> String? {
        let sp = secondaryPoolDisplay(llm.secondaryPoolName)
        let wins: [(String, QuotaWindow?)] = [
            ("5h", llm.fiveHour),
            (L("周", "weekly"), llm.sevenDay),
            (L("月", "monthly"), llm.monthly),
            ("\(sp) 5h", llm.secondaryFiveHour),
            ("\(sp) \(L("周", "weekly"))", llm.secondarySevenDay)
        ]
        var best: (label: String, burn: Burn, eta: String)? = nil
        let profile = history.activityProfile(for: llm.name)
        for (label, w) in wins {
            guard let w, let b = w.burn(now: nowTS, profile: profile),
                  let at = b.exhaustAt, let eta = Fmt.countdown(to: at, now: nowTS) else { continue }
            if best == nil || b.projectedAtReset > best!.burn.projectedAtReset {
                best = (label, b, eta)
            }
        }
        guard let best else { return nil }
        return L("\(best.label) \(best.eta) 后打满", "\(best.label) full in \(best.eta)")
    }

    static func cardTooltip(for llm: DetectedLLMRuntime, nowTS: TimeInterval, history: UsageHistory.Snapshot) -> String {
        var lines: [String] = []
        let head = llm.tier.isEmpty ? llm.name : "\(llm.name) · \(llm.tier)"
        lines.append(head)
        if let b = burnLine(for: llm, nowTS: nowTS, history: history) {
            lines.append(b.text)
        }
        let parts = footerParts(for: llm, nowTS: nowTS)
        if !parts.resets.isEmpty { lines.append(parts.resets) }
        if !parts.stale.isEmpty { lines.append(parts.stale) }
        if !llm.quotaNote.isEmpty { lines.append(llm.quotaNote) }
        if !llm.extraLine.isEmpty { lines.append(llm.extraLine) }
        return lines.joined(separator: "\n")
    }

    static func footerParts(for llm: DetectedLLMRuntime, nowTS: TimeInterval) -> (resets: String, stale: String) {
        let sp = secondaryPoolDisplay(llm.secondaryPoolName)
        let windows: [(String, QuotaWindow?)] = [
            ("5H", llm.fiveHour), ("W", llm.sevenDay), ("M", llm.monthly),
            (L("\(sp)5H", "\(sp) 5H"), llm.secondaryFiveHour),
            (L("\(sp)W", "\(sp) W"), llm.secondarySevenDay)
        ]
        let present = windows.compactMap { $0.1 }
        let allRolling = !present.isEmpty && present.allSatisfy(\.isRolling)
        let resets = windows.compactMap { label, w -> String? in
            guard let w else { return nil }
            if w.isRolling, let r = w.resetsAt, r <= nowTS { return "\(label) " + L("待刷新", "refreshing") }
            guard let c = Fmt.countdown(to: w.resetsAt, now: nowTS) else { return nil }
            return w.isRolling && !allRolling ? "\(label) \(c)" + L("释放", " frees") : "\(label) \(c)"
        }
        var stale: [String] = []
        if let a = [llm.fiveHour, llm.sevenDay, llm.monthly].compactMap({ $0?.ageSeconds(now: nowTS) }).max(), a > 300 {
            stale.append(L("记录于 \(Fmt.agoShort(a))", "recorded \(Fmt.agoShort(a))"))
        }
        if let a = [llm.secondaryFiveHour, llm.secondarySevenDay].compactMap({ $0?.ageSeconds(now: nowTS) }).max(), a > 300 {
            stale.append(L("\(sp) 记录于 \(Fmt.agoShort(a))", "\(sp) recorded \(Fmt.agoShort(a))"))
        }
        let prefix = allRolling ? L("下一笔释放 ", "Next frees ") : L("重置 ", "Resets ")
        return (resets.isEmpty ? "" : prefix + resets.joined(separator: " · "), stale.joined(separator: " · "))
    }

    static func burnLine(for llm: DetectedLLMRuntime, nowTS: TimeInterval, history: UsageHistory.Snapshot) -> (text: String, over: Bool)? {
        let wins: [(String, QuotaWindow?)] = [
            ("5h", llm.fiveHour),
            (L("周", "weekly"), llm.sevenDay),
            (L("月", "monthly"), llm.monthly),
            ("\(secondaryPoolDisplay(llm.secondaryPoolName))5h", llm.secondaryFiveHour),
            ("\(secondaryPoolDisplay(llm.secondaryPoolName))\(L("周", "weekly"))", llm.secondarySevenDay)
        ]
        var best: (label: String, burn: Burn)? = nil
        let profile = history.activityProfile(for: llm.name)
        for (label, w) in wins {
            guard let w, let b = w.burn(now: nowTS, profile: profile) else { continue }
            if best == nil || b.projectedAtReset > best!.burn.projectedAtReset { best = (label, b) }
        }
        guard let (label, b) = best else { return nil }
        let pace = b.perActiveDay == nil ? L("按当前节奏", "at current rate") : L("按作息", "at your usual pace")
        if let at = b.exhaustAt, let eta = Fmt.countdown(to: at, now: nowTS) {
            return (L("\(label) \(pace) \(eta) 后打满（重置时 \(b.projectedAtReset)%）",
                      "\(label) \(pace): full in \(eta) (\(b.projectedAtReset)% at reset)"), true)
        }
        return (L("\(label) \(pace)，到重置 \(b.projectedAtReset)%",
                  "\(label) \(pace): \(b.projectedAtReset)% at reset"), false)
    }
}
