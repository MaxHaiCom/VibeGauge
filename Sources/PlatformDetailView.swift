import SwiftUI

struct PlatformDetailView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let llm: DetectedLLMRuntime
    let nowTS: TimeInterval
    let history: UsageHistory.Snapshot
    let cliUsage: [CLIUsage]
    var isDemo: Bool = false

    private var ringItems: [(label: String, win: QuotaWindow)] {
        var out: [(String, QuotaWindow)] = []
        let sp = PlatformCardHelpers.secondaryPoolDisplay(llm.secondaryPoolName)
        if let fh = llm.fiveHour { out.append((L("5 小时窗口", "5h window"), fh)) }
        if let sd = llm.sevenDay { out.append((llm.name == "Grok" ? L("周窗口", "weekly window") : L("7 天窗口", "7d window"), sd)) }
        if let m = llm.monthly { out.append((L("月窗口", "monthly window"), m)) }
        if let sf = llm.secondaryFiveHour { out.append(("\(sp) 5h", sf)) }
        if let sw = llm.secondarySevenDay { out.append((L("\(sp)池 周", "\(sp) weekly"), sw)) }
        return out
    }

    var body: some View {
        let d = llm.platformDetail
        VStack(alignment: .leading, spacing: VGSpacing.sectionGap) {
            // 1. 额度环（≤3 环单行，≥4 环 2 列 Grid）
            if !ringItems.isEmpty {
                PanelCard(padding: 14, spacing: 0) {
                    if ringItems.count <= 3 {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(Array(ringItems.enumerated()), id: \.offset) { _, item in
                                quotaRing(label: item.label, win: item.win, size: 80)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            ForEach(Array(ringItems.enumerated()), id: \.offset) { _, item in
                                quotaRing(label: item.label, win: item.win, size: 68)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }

            // 1.1 多账号额度（Orca 管理的多个已验证账号）
            if llm.accounts.count > 1 {
                VGGroupSection(L("多账号额度", "Accounts"), trailing: {
                    Text(L("\(llm.accounts.count) 个已验证", "\(llm.accounts.count) verified"))
                        .font(VGTypography.micro)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }) {
                    PanelCard(spacing: 8) {
                        ForEach(Array(llm.accounts.enumerated()), id: \.element.id) { idx, acct in
                            if idx > 0 { VGHairline() }
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    StatusDot(color: acct.isActive ? .green : .secondary.opacity(0.45), size: 5)
                                    Text(acct.label)
                                        .font(VGTypography.captionSemibold)
                                        .lineLimit(1)
                                    if acct.isActive {
                                        VGNeutralTag(text: L("当前", "Active"))
                                    }
                                    Spacer(minLength: 4)
                                    if let age = [acct.fiveHour, acct.sevenDay].compactMap({ $0?.ageSeconds(now: nowTS) }).min() {
                                        Text(Fmt.agoShort(age))
                                            .font(VGTypography.tiny)
                                            .monospacedDigit()
                                            .foregroundColor(.secondary)
                                    }
                                }
                                HStack(spacing: 10) {
                                    if let fh = acct.fiveHour {
                                        accountPoolPill("5H", fh)
                                    }
                                    if let sd = acct.sevenDay {
                                        accountPoolPill("W", sd)
                                    }
                                    if acct.fiveHour == nil && acct.sevenDay == nil {
                                        Text(L("暂无额度读数", "No quota reading yet"))
                                            .font(VGTypography.micro)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                if acct.secondaryFiveHour != nil || acct.secondarySevenDay != nil {
                                    let p3 = [
                                        acct.secondaryFiveHour.map { "3P 5H \($0.effectivePct(now: nowTS))%" },
                                        acct.secondarySevenDay.map { "3P W \($0.effectivePct(now: nowTS))%" }
                                    ].compactMap { $0 }.joined(separator: " · ")
                                    Text(p3)
                                        .font(VGTypography.tiny)
                                        .monospacedDigit()
                                        .foregroundColor(.secondary.opacity(0.85))
                                }
                            }
                            .help(acct.maskedLabel)
                        }
                    }
                }
            }

            // 1.2 按模型独立额度
            if !llm.subQuotas.isEmpty {
                VGGroupSection(L("按模型独立额度", "Per-model pools")) {
                    PanelCard(spacing: 6) {
                        ForEach(Array(llm.subQuotas.enumerated()), id: \.element.id) { idx, q in
                            if idx > 0 { VGHairline() }
                            let pct = q.window.effectivePct(now: nowTS)
                            let color = VGPalette.quotaColor(pct, scheme: scheme)
                            HStack(spacing: 6) {
                                Text(q.name).font(VGTypography.captionMedium).lineLimit(1)
                                Spacer(minLength: 4)
                                MiniProgressBar(value: Double(pct) / 100, color: color, width: 60, height: 4)
                                Text(q.window.trust(now: nowTS) == .awaiting ? "—" : "\(pct)%")
                                    .font(VGTypography.microBold)
                                    .monospacedDigit()
                                    .foregroundColor(pct >= 80 ? color : .primary)
                                    .frame(width: 32, alignment: .trailing)
                                Text(q.window.resetText(now: nowTS) ?? "")
                                    .font(VGTypography.micro)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            // 1.5 燃烧速率
            burnSection

            // 2. 其他额度桶
            if !d.extraPools.isEmpty {
                VGGroupSection(L("其他额度桶", "Other quota pools")) {
                    PanelCard(spacing: 6) {
                        ForEach(Array(d.extraPools.enumerated()), id: \.offset) { idx, item in
                            if idx > 0 { VGHairline() }
                            let pct = item.1.effectivePct(now: nowTS)
                            let color = VGPalette.quotaColor(pct, scheme: scheme)
                            HStack(spacing: 6) {
                                Text(item.0).font(VGTypography.caption).foregroundColor(.secondary).lineLimit(1)
                                Spacer(minLength: 4)
                                MiniProgressBar(value: Double(pct) / 100.0, color: color, width: 48, height: 4)
                                Text(item.1.trust(now: nowTS) == .awaiting ? "—" : "\(pct)%")
                                    .font(VGTypography.microBold)
                                    .monospacedDigit()
                                    .foregroundColor(pct >= 80 ? color : .primary)
                                    .fixedSize()
                                if let c = item.1.shortResetText(now: nowTS) {
                                    Text(c).font(VGTypography.micro).foregroundColor(.secondary).fixedSize()
                                }
                            }
                        }
                    }
                }
            }

            // 3. 订阅 / 账号信息
            if !d.rows.isEmpty {
                VGGroupSection(L("订阅与账号", "Subscription & account"), trailing: {
                    if !llm.tier.isEmpty { VGNeutralTag(text: llm.tier) }
                }) {
                    PanelCard(spacing: 6) {
                        ForEach(Array(d.rows.enumerated()), id: \.offset) { idx, row in
                            if idx > 0 { VGHairline() }
                            VGKeyValueRow(
                                label: row.0,
                                value: row.1,
                                mono: Self.isCodeLike(row.1),
                                valueLineLimit: 2
                            )
                        }
                    }
                }
            }

            // 4. 活跃会话
            if !d.sessions.isEmpty {
                VGGroupSection(L("活跃会话", "Active sessions"), trailing: {
                    Text(L("\(d.sessions.count) 个", "\(d.sessions.count)"))
                        .font(VGTypography.micro)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }) {
                    PanelCard(spacing: 6) {
                        ForEach(Array(d.sessions.enumerated()), id: \.element.id) { idx, se in
                            if idx > 0 { VGHairline() }
                            SessionRowView(session: se, shortPath: shortPath(se.cwd), isDemo: isDemo)
                        }
                    }
                }
            }

            // 5. 今日用量
            if let u = cliUsage.first(where: {
                let un = $0.name.lowercased().replacingOccurrences(of: " code", with: "")
                let ln = llm.name.lowercased()
                return un.hasPrefix(ln) || ln.hasPrefix(un) || (ln.contains("gemini") && un.contains("antigravity"))
            }) {
                VGGroupSection(L("今日用量", "Today's usage")) {
                    PanelCard(spacing: 8) {
                        if u.hasTokens {
                            HStack(spacing: 0) {
                                detailMetric(L("上下文", "Context"), Fmt.tokens(u.ctx))
                                detailMetric(L("输出", "Output"), Fmt.tokens(u.out))
                                detailMetric(L("思考", "Reasoning"), Fmt.tokens(u.think))
                                detailMetric(L("调用", "Calls"), "\(u.requests)")
                            }
                            HStack(spacing: 6) {
                                Text(L("缓存命中", "Cache hit")).font(VGTypography.micro).foregroundColor(.secondary)
                                LinearMeterBar(value: u.cacheHitRate / 100.0, color: .green.opacity(0.88), height: 4.5)
                                Text(String(format: "%.1f%%", u.cacheHitRate))
                                    .font(VGTypography.microBold)
                                    .monospacedDigit()
                                    .fixedSize()
                            }
                        } else {
                            Text(u.turns > 0 ? L("\(u.turns) 轮 · \(u.note)", "\(u.turns) turns · \(u.note)") : u.note)
                                .font(VGTypography.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }

            // 6. 数据来源
            if !d.sourceFiles.isEmpty {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(L("数据来源（只读本机文件）", "Data sources (local files only)"))
                        .font(VGTypography.microSemibold)
                        .foregroundColor(.secondary)
                    ForEach(d.sourceFiles, id: \.self) { f in
                        Text(f)
                            .font(VGTypography.microMono)
                            .foregroundColor(.secondary.opacity(0.75))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var burnSection: some View {
        let profile = history.activityProfile(for: llm.name)
        let sp = PlatformCardHelpers.secondaryPoolDisplay(llm.secondaryPoolName)
        let burns: [(String, Burn)] = [
            (L("5 小时", "5h"), llm.fiveHour),
            (L("周", "weekly"), llm.sevenDay),
            (L("月", "monthly"), llm.monthly),
            ("\(sp) \(L("5 小时", "5h"))", llm.secondaryFiveHour),
            ("\(sp) \(L("周", "weekly"))", llm.secondarySevenDay)
        ].compactMap { label, w in w?.burn(now: nowTS, profile: profile).map { (label, $0) } }

        if !burns.isEmpty {
            VGGroupSection(L("燃烧速率", "Burn rate"), trailing: {
                if let profile, burns.contains(where: { $0.1.perActiveDay != nil }) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary.opacity(0.7))
                        .help(L("周额度按近 7 天作息推算：常用 \(profile.activeHoursText)，其余钟点几乎不计；速度按每活跃天",
                                "Weekly forecast follows your last 7 days: usual hours \(profile.activeHoursText), other hours barely count; rate per active day"))
                }
            }) {
                PanelCard(spacing: 7) {
                    ForEach(Array(burns.enumerated()), id: \.offset) { idx, item in
                        if idx > 0 { VGHairline() }
                        let b = item.1
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.0).font(VGTypography.captionSemibold).foregroundColor(.primary)
                                Spacer(minLength: 4)
                                Text(b.perActiveDay.map { String(format: L("%.1f%%/活跃天", "%.1f%%/day"), $0) }
                                     ?? String(format: L("%.1f%%/小时", "%.1f%%/h"), b.pctPerHour))
                                    .font(VGTypography.captionMedium)
                                    .monospacedDigit()
                                Text(L("→ \(b.projectedAtReset)%", "→ \(b.projectedAtReset)%"))
                                    .font(VGTypography.microSemibold)
                                    .monospacedDigit()
                                    .foregroundColor(b.projectedAtReset >= 100 ? .orange : .secondary)
                            }
                            HStack(spacing: 5) {
                                if b.isRecent {
                                    let sky = scheme == .dark
                                        ? Color(red: 0.46, green: 0.78, blue: 1.0)
                                        : Color(red: 0.10, green: 0.46, blue: 0.82)
                                    Text(b.basis)
                                        .font(VGTypography.tiny.weight(.medium))
                                        .foregroundColor(sky)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(Color(red: 0.38, green: 0.74, blue: 1.0).opacity(0.14)))
                                } else {
                                    Text(b.basis)
                                        .font(VGTypography.micro)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if let at = b.exhaustAt, let eta = Fmt.countdown(to: at, now: nowTS) {
                                    Text(L("预计 \(eta) 后打满", "full in \(eta)"))
                                        .font(VGTypography.microSemibold)
                                        .monospacedDigit()
                                        .foregroundColor(.orange)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func quotaRing(label: String, win: QuotaWindow, size: CGFloat) -> some View {
        let pct = win.effectivePct(now: nowTS)
        let color = VGPalette.quotaColor(pct, scheme: scheme)
        let trust = win.trust(now: nowTS)
        let trimTarget = trust == .awaiting ? 0 : max(0.005, min(1.0, Double(pct) / 100.0))
        let resetPart = win.resetText(now: nowTS) ?? ""
        let ageSecs = win.ageSeconds(now: nowTS)
        let lineW: CGFloat = size >= 76 ? 6.5 : 5.5
        return VStack(spacing: 5) {
            ZStack {
                Circle()
                    .stroke(scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08), lineWidth: lineW)
                Circle()
                    .trim(from: 0, to: trimTarget)
                    .stroke(VGPalette.quotaGradient(pct, scheme: scheme), style: StrokeStyle(lineWidth: lineW, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: color.opacity(scheme == .dark ? 0.32 : 0.14), radius: 6, x: 0, y: 1)
                    .animation(reduceMotion ? nil : VGMotion.meter, value: trimTarget)
                VStack(spacing: 1) {
                    VGPercentText(
                        pct: pct,
                        awaiting: trust == .awaiting,
                        digitSize: size >= 76 ? 22 : 18,
                        color: pct >= 80 && trust != .awaiting ? color : .primary
                    )
                    Text(trust == .awaiting ? L("新周期", "new") : L("已用", "used"))
                        .font(VGTypography.tiny)
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: size, height: size)

            Text(label)
                .font(VGTypography.captionSemibold)
                .multilineTextAlignment(.center)
            Text([resetPart, trust == .reported ? "" : win.trustText(now: nowTS)].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(VGTypography.micro)
                .monospacedDigit()
                .foregroundColor(trust == .reported ? .secondary : .orange)
                .multilineTextAlignment(.center)
                .lineLimit(1)
            if let a = ageSecs, a > 300 {
                Text(L("记录于 \(Fmt.agoShort(a))", "recorded \(Fmt.agoShort(a))"))
                    .font(VGTypography.tiny)
                    .foregroundColor(.orange)
            }
        }
        .help(ageSecs.map { L("记录于 \(Fmt.agoShort($0)) · \(win.trustText(now: nowTS))", "Recorded \(Fmt.agoShort($0)) · \(win.trustText(now: nowTS))") } ?? win.trustText(now: nowTS))
        .accessibilityElement(children: .combine)
    }

    private func accountPoolPill(_ label: String, _ win: QuotaWindow) -> some View {
        let pct = win.effectivePct(now: nowTS)
        let awaiting = win.trust(now: nowTS) == .awaiting
        let color = VGPalette.quotaColor(pct, scheme: scheme)
        return HStack(spacing: 4) {
            Text(label)
                .font(VGTypography.tiny.weight(.medium))
                .foregroundColor(.secondary)
                .frame(width: 16, alignment: .leading)
            MiniProgressBar(value: awaiting ? 0 : Double(pct) / 100.0, color: color, width: 32, height: 3.5)
            Text(awaiting ? "—" : "\(pct)%")
                .font(VGTypography.microBold)
                .monospacedDigit()
                .foregroundColor(!awaiting && pct >= 80 ? color : .primary)
                .frame(width: 28, alignment: .trailing)
            Text(!awaiting ? (win.shortResetText(now: nowTS) ?? "") : "")
                .font(VGTypography.tiny)
                .monospacedDigit()
                .foregroundColor(.secondary.opacity(0.8))
                .frame(width: 34, alignment: .leading)
                .lineLimit(1)
        }
    }

    private func detailMetric(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit()
            Text(label).font(VGTypography.micro).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private static func isCodeLike(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("~/") || trimmed.hasPrefix("/") || trimmed.hasPrefix("key ") { return true }
        let hasCJK = trimmed.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        if hasCJK { return false }
        return trimmed.components(separatedBy: " ").count <= 3
    }

    private func shortPath(_ p: String) -> String {
        var s = p.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        let parts = s.split(separator: "/")
        if parts.count > 3 { s = "~/…/" + parts.suffix(2).joined(separator: "/") }
        return s
    }
}

private struct SessionRowView: View {
    let session: SessionInfo
    let shortPath: String
    let isDemo: Bool

    @State private var hovered = false
    @State private var copyHovered = false
    @State private var revealHovered = false
    @State private var copied = false
    @State private var copyTask: Task<Void, Never>? = nil

    private var expandedPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if session.cwd.hasPrefix("~/") { return home + String(session.cwd.dropFirst()) }
        return session.cwd
    }

    private var canReveal: Bool {
        !isDemo && session.cwd != "?" && FileManager.default.fileExists(atPath: expandedPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                StatusDot(color: .green, size: 4.5)
                Text(shortPath)
                    .font(VGTypography.captionMedium)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 4)
                Text(Fmt.agoShort(session.startedAgo).replacingOccurrences(of: L("前", " ago"), with: ""))
                    .font(VGTypography.micro)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .fixedSize()
                Text(String(format: "%.0f MB", session.memMB))
                    .font(VGTypography.micro)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .fixedSize()
            }
            HStack(spacing: 6) {
                Text("pid " + String(session.pid))
                    .font(VGTypography.microMono)
                    .foregroundColor(.secondary.opacity(0.75))
                Spacer(minLength: 4)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\(session.cwd) (pid \(session.pid))", forType: .string)
                    copyTask?.cancel()
                    withAnimation(VGMotion.press) { copied = true }
                    copyTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_300_000_000)
                        guard !Task.isCancelled else { return }
                        withAnimation(VGMotion.press) { copied = false }
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(copied ? .green : (copyHovered ? .primary : .secondary))
                        .frame(width: 18, height: 18)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(copyHovered ? 0.09 : 0)))
                        .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(VGPressButtonStyle(scale: 0.9))
                .onHover { copyHovered = $0 }
                .opacity(hovered || copied ? 1.0 : 0.5)
                .help(L("复制路径和 PID", "Copy path and PID"))
                .accessibilityLabel(L("复制会话路径和 PID", "Copy session path and PID"))

                if canReveal {
                    Button {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: expandedPath)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(revealHovered ? .primary : .secondary)
                            .frame(width: 18, height: 18)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(revealHovered ? 0.09 : 0)))
                            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    .buttonStyle(VGPressButtonStyle(scale: 0.9))
                    .onHover { revealHovered = $0 }
                    .opacity(hovered ? 1.0 : 0.5)
                    .help(L("在访达中打开目录", "Reveal in Finder"))
                    .accessibilityLabel(L("在访达中打开目录", "Reveal in Finder"))
                }
            }
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .help(session.cwd)
    }
}
