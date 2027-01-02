import SwiftUI

enum APIPresenter {
    static func money(_ v: Double, _ currency: String) -> String {
        let sym = currency == "CNY" ? "¥" : (currency == "USD" ? "$" : currency + " ")
        return v < 0.01 && v > 0 ? "\(sym)<0.01" : String(format: "%@%.2f", sym, v)
    }

    static func upstreamCard(_ p: APIProviderStatus, api: ProxyStatus, nowTS: TimeInterval) -> DetectedLLMRuntime {
        var tokens = ""
        if p.calls > 0 {
            let shown = p.isSubscription ? 3 : 2
            let models = p.models.prefix(shown).joined(separator: " / ") + (p.models.count > shown ? " …" : "")
            let metrics = L("上下文 \(Fmt.tokens(p.ctx)) · 输出 \(Fmt.tokens(p.out))", "context \(Fmt.tokens(p.ctx)) · output \(Fmt.tokens(p.out))")
                + (p.ctx > 0 ? String(format: L(" · 命中 %.0f%%", " · %.0f%% hit"), p.cacheHitRate) : "")
            // 整行订阅卡拆为两行避免截断输出与命中率
            tokens = p.isSubscription ? "\(models)\n\(metrics)" : "\(models) · \(metrics)"
        }
        var headerLine = ""
        if let hw = p.headerWindow {
            let pct = hw.trust(now: nowTS) == .awaiting ? "—" : "\(hw.effectivePct(now: nowTS))%"
            headerLine = L("限流 \(p.headerLabel) 已用 \(pct)", "Rate limit \(p.headerLabel): \(pct) used")
            if let c = Fmt.countdown(to: hw.resetsAt, now: nowTS) { headerLine += L(" · 重置 \(c)", " · resets \(c)") }
        }
        let sub: String
        if !headerLine.isEmpty, p.balanceText.isEmpty, p.fiveHour == nil { sub = headerLine }
        else if !p.balanceText.isEmpty { sub = p.balanceText }
        else if !p.quotaError.isEmpty { sub = L("额度: ", "Quota: ") + String(p.quotaError.prefix(24)) }
        else if !p.quotaSource.isEmpty { sub = p.quotaSource }
        else { sub = p.calls > 0 ? L("无额度接口 · 只记调用", "No quota API · calls only") : L("今日无调用", "No calls today") }

        var obs: [String] = []
        if p.p95ms > 0 { obs.append("p50 \(Fmt.ms(p.p50ms)) · p95 \(Fmt.ms(p.p95ms))") }
        if p.unknownUsage > 0 { obs.append(L("\(p.unknownUsage) 次用量未知", "\(p.unknownUsage) without usage")) }
        if p.errors > 0 {
            obs.append(String(format: L("%d 错(%.0f%%)", "%d errors (%.0f%%)"), p.errors, p.errorRate)
                       + (p.count429 > 0 ? L(" 含 \(p.count429) 限流", " incl. \(p.count429) rate-limited") : ""))
        }
        if let c = p.cost { obs.append(money(c, p.costCurrency)) }
        var card = DetectedLLMRuntime(
            name: p.displayName,
            isRunning: nowTS - p.lastTS < 120,
            tier: p.plan.isEmpty ? "API Key" : p.plan,
            detail: p.callsObserved ? L("\(p.calls) 次", "\(p.calls) calls") : L("未经代理", "No proxy"),
            fiveHour: p.fiveHour,
            sevenDay: p.sevenDay,
            quotaSubtitle: sub,
            extraLine: tokens,
            extraLine2: obs.joined(separator: " · "),
            quotaNote: p.quotaIsEstimate ? L("估算 · ", "Estimated · ") + p.estimateNote : "",
            platformDetail: apiDetail(p, api: api, nowTS: nowTS)
        )
        card.cardID = p.id
        card.monthly = p.monthly
        card.subQuotas = p.subQuotas
        card.isFullWidth = p.isSubscription
        return card
    }

    static func apiDetail(_ p: APIProviderStatus, api: ProxyStatus, nowTS: TimeInterval) -> PlatformDetail {
        var d = PlatformDetail()
        d.rows.append((L("上游主机", "Upstream host"), p.host))
        if !p.plan.isEmpty { d.rows.append((L("套餐", "Plan"), p.plan)) }
        d.rows.append((L("今日调用", "Today's calls"), p.callsObserved ? L("\(p.calls) 次", "\(p.calls)") : L("没有经过记账代理，本机数不到调用次数", "Not through the accounting proxy; calls are not counted")))
        if p.p95ms > 0 {
            d.rows.append((L("延迟 p50 / p95", "Latency p50 / p95"), "\(Fmt.ms(p.p50ms)) / \(Fmt.ms(p.p95ms))"))
            d.rows.append((L("最慢一次", "Slowest"), Fmt.ms(p.maxms)))
        }
        d.rows.append((L("错误率", "Error rate"), p.calls > 0 ? String(format: L("%.1f%%（%d / %d）", "%.1f%% (%d / %d)"), p.errorRate, p.errors, p.calls) : "—"))
        if p.count429 > 0 { d.rows.append((L("429 限流", "429 rate-limited"), L("\(p.count429) 次", "\(p.count429)"))) }
        if p.ctx > 0 {
            d.rows.append((L("输入 / 输出", "Input / output"), "\(Fmt.tokens(p.ctx)) / \(Fmt.tokens(p.out))"))
            d.rows.append((L("缓存命中", "Cache hit rate"), String(format: L("%.0f%%（读 %@）", "%.0f%% (read %@)"), p.cacheHitRate, Fmt.tokens(p.cacheRead))))
        }
        if p.quotaIsEstimate {
            d.rows.append((L("额度口径", "Quota basis"), L("估算：本机记账请求数 ÷ 套餐上限", "Estimated: locally logged requests ÷ plan limit")))
            d.rows.append((L("套餐上限", "Plan limit"), p.planLimitText))
            d.rows.append((L("估算底数", "Estimate basis"), p.estimateNote))
            d.rows.append((L("注意", "Note"), L("走代理之外的调用算不进来，会偏低", "Calls outside the proxy are not counted; the estimate may be low")))
        }
        if let c = p.cost {
            d.rows.append((L("今日花费（估）", "Today's cost (estimated)"), money(c, p.costCurrency) + (api.priceAsOf.isEmpty ? "" : L(" · 价目表 \(api.priceAsOf)", " · price table \(api.priceAsOf)"))))
        } else if p.calls > 0 {
            d.rows.append((L("今日花费", "Today's cost"), api.hasPriceTable ? L("该模型不在价目表里", "Model not in price table") : L("未配置价目表", "Price table not configured")))
        }
        if let hw = p.headerWindow {
            let pct = hw.trust(now: nowTS) == .awaiting ? "—" : "\(hw.effectivePct(now: nowTS))%"
            var v = L("已用 \(pct)（按 \(p.headerLabel)）", "\(pct) used (from \(p.headerLabel))")
            if let c = Fmt.countdown(to: hw.resetsAt, now: nowTS) { v += L(" · 重置 \(c)", " · resets \(c)") }
            if let age = hw.ageSeconds(now: nowTS) { v += L(" · 取自 \(Fmt.agoShort(age))的调用", " · from a call \(Fmt.agoShort(age))") }
            d.rows.append((L("限流余量（响应头）", "Rate-limit headroom (response headers)"), v))
        }
        if !p.models.isEmpty { d.rows.append((L("模型", "Models"), p.models.joined(separator: ", "))) }
        if !p.balanceText.isEmpty { d.rows.append((L("余额", "Balance"), p.balanceText)) }
        if !p.quotaSource.isEmpty { d.rows.append((L("额度来源", "Quota source"), p.quotaSource)) }
        if !p.quotaError.isEmpty { d.rows.append((L("额度接口", "Quota API"), p.quotaError)) }
        for k in p.keys {
            var v = L("\(k.calls) 次", "\(k.calls)")
            if k.errors > 0 { v += L(" · \(k.errors) 错", " · \(k.errors) errors") }
            if k.ctx > 0 { v += " · \(Fmt.tokens(k.ctx))→\(Fmt.tokens(k.out))" }
            if let c = k.cost { v += " · " + money(c, p.costCurrency) }
            d.rows.append(("key \(k.fingerprint)", v))
        }
        d.sourceFiles = ["~/.config/vibegauge/api-calls.jsonl", "~/.config/vibegauge/api-quota.json"]
        if api.hasPriceTable { d.sourceFiles.append("~/.config/vibegauge/prices.json") }
        if p.quotaIsEstimate { d.sourceFiles.append("~/.config/vibegauge/plans.json") }
        return d
    }
}

struct APITabView: View {
    @Environment(\.colorScheme) private var scheme
    let report: ScanReport
    let history: UsageHistory.Snapshot
    let apiCards: [DetectedLLMRuntime]
    let planCards: [DetectedLLMRuntime]
    let nowTS: TimeInterval
    @Binding var expandedCards: Set<String>
    let actions: PanelActions
    let onOpenDetail: (DetectedLLMRuntime) -> Void
    var onLayoutChange: (() -> Void)? = nil
    @State private var copied = false
    @State private var copyHovered = false
    @State private var copyTask: Task<Void, Never>? = nil

    var body: some View {
        let api = report.api
        VStack(alignment: .leading, spacing: VGSpacing.sectionGap) {
            VGGroupSection(L("API Key 调用", "API key calls"), trailing: {
                HStack(spacing: 4) {
                    StatusDot(color: api.running ? .green : (api.installed ? .orange : .secondary.opacity(0.4)), size: 5)
                    Text(api.running ? L("代理 :\(api.port)", "Proxy :\(api.port)")
                         : (api.installed ? L("未运行", "Stopped") : L("未安装", "Not installed")))
                        .font(VGTypography.microMedium)
                        .monospacedDigit()
                        .foregroundColor(api.installed && !api.running ? .orange : .secondary)
                }
            }) {
                if apiCards.isEmpty && !planCards.isEmpty {
                    PanelCard {
                        Text(L("这里只放按量计费的 API key。经代理的订阅（\(planCards.map(\.name).joined(separator: "、"))）在「订阅」页。",
                               "Pay-as-you-go API keys only. Subscriptions through the proxy (\(planCards.map(\.name).joined(separator: ", "))) are on Plans."))
                            .font(VGTypography.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if apiCards.isEmpty {
                    PanelCard {
                        Text(api.installed
                             ? L("把 BASE_URL 前加上 http://127.0.0.1:\(api.port)/ 即可记账。",
                                 "Prefix BASE_URL with http://127.0.0.1:\(api.port)/ to log calls.")
                             : L("点击下方「安装并启动」，再为 BASE_URL 添加本地代理前缀。",
                                 "Click “Install & start” below, then prefix your BASE_URL with the local proxy."))
                            .font(VGTypography.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Grid(horizontalSpacing: VGSpacing.gridGap, verticalSpacing: VGSpacing.gridGap) {
                        ForEach(Array(stride(from: 0, to: apiCards.count, by: 2)), id: \.self) { i in
                            GridRow {
                                PlatformCardView(
                                    llm: apiCards[i], nowTS: nowTS, history: history,
                                    isExpanded: expandedCards.contains(apiCards[i].id),
                                    canOpenDetail: PlatformCardHelpers.canOpenDetail(apiCards[i]),
                                    onToggleExpand: { toggle(apiCards[i].id) },
                                    onOpenDetail: { onOpenDetail(apiCards[i]) },
                                    onConnectQuota: { actions.setQuotaBridge($0, true) },
                                    onLayoutChange: onLayoutChange
                                )
                                if i + 1 < apiCards.count {
                                    PlatformCardView(
                                        llm: apiCards[i + 1], nowTS: nowTS, history: history,
                                        isExpanded: expandedCards.contains(apiCards[i + 1].id),
                                        canOpenDetail: PlatformCardHelpers.canOpenDetail(apiCards[i + 1]),
                                        onToggleExpand: { toggle(apiCards[i + 1].id) },
                                        onOpenDetail: { onOpenDetail(apiCards[i + 1]) },
                                        onConnectQuota: { actions.setQuotaBridge($0, true) },
                                        onLayoutChange: onLayoutChange
                                    )
                                } else {
                                    Color.clear.frame(height: 0)
                                }
                            }
                        }
                    }
                }
            }

            VGGroupSection(L("代理与额度密钥", "Proxy & quota keys")) {
                PanelCard(spacing: 9) {
                    let cov = api.coverage
                    if !cov.entries.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: cov.directCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                                .font(.system(size: 10))
                                .foregroundColor(cov.directCount > 0 ? .orange : .green)
                            Text(L("记账覆盖 \(cov.proxiedCount)/\(cov.entries.count)", "Coverage \(cov.proxiedCount)/\(cov.entries.count)"))
                                .font(VGTypography.captionMedium)
                                .monospacedDigit()
                            if cov.directCount > 0 {
                                Text(L("· 未接 ", "· direct ") + cov.entries.filter { !$0.proxied }.prefix(2).map(\.host).joined(separator: " "))
                                    .font(VGTypography.micro)
                                    .foregroundColor(.orange)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .help(cov.entries.map { "\($0.proxied ? "✓" : "✗") \($0.name) → \($0.host)  (\($0.file):\($0.line))" }.joined(separator: "\n"))
                        VGHairline()
                    }

                    HStack(spacing: 8) {
                        if api.installed {
                            HStack(spacing: 6) {
                                Text(verbatim: "http://127.0.0.1:\(api.port)/")
                                    .font(VGTypography.microMono)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button {
                                    actions.copyProxyPrefix()
                                    copyTask?.cancel()
                                    withAnimation(VGMotion.press) { copied = true }
                                    copyTask = Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                                        guard !Task.isCancelled else { return }
                                        withAnimation(VGMotion.press) { copied = false }
                                    }
                                } label: {
                                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundColor(copied ? .green : (copyHovered ? .primary : .secondary))
                                        .frame(width: 18, height: 18)
                                        .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(Color.primary.opacity(copyHovered ? 0.09 : 0)))
                                        .contentShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                                }
                                .buttonStyle(VGPressButtonStyle(scale: 0.92))
                                .onHover { copyHovered = $0 }
                                .help(copied ? L("已复制", "Copied") : L("复制代理地址前缀", "Copy proxy URL prefix"))
                                .accessibilityLabel(L("复制代理地址前缀", "Copy proxy URL prefix"))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(VGPalette.recessedFill(scheme)))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(VGPalette.hairline(scheme), lineWidth: 0.5))

                            VGCompactButton(
                                title: L("卸载", "Uninstall"),
                                style: .ghost,
                                hoverDestructive: true,
                                action: actions.uninstallProxy
                            )
                            .padding(.trailing, -5)
                        } else {
                            Text(L("LaunchAgent 登录自启，不依赖本 App", "LaunchAgent starts at login, standalone"))
                                .font(VGTypography.micro)
                                .foregroundColor(.secondary)
                            Spacer()
                            VGCompactButton(
                                title: L("安装并启动", "Install & start"),
                                style: .accent,
                                action: actions.installProxy
                            )
                        }
                    }

                    VGHairline()
                    keySourceRows
                }
            }
        }
    }

    private var keySourceRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(L("查额度的 API key", "API keys for quota"))
                    .font(VGTypography.captionSemibold)
                Image(systemName: "info.circle")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary.opacity(0.75))
                    .help(L("不走记账代理也能看到余额 / 额度：key 只存本机钥匙串，只发给该厂商自己的用量接口。",
                            "See balance / quota without the proxy: keys stay in your Keychain and go only to that provider's own usage endpoint."))
                Spacer(minLength: 4)
                VGCompactButton(
                    title: L("添加", "Add"),
                    icon: "plus",
                    style: .accent,
                    action: actions.addUsageKey
                )
                .help(L("添加 API key 查额度…", "Add an API key for quota…"))
            }

            ForEach(report.registeredUsageKeys) { k in
                HStack(spacing: 6) {
                    VGBrandBadge(name: k.name, size: 15)
                    Text(k.name).font(VGTypography.captionMedium)
                    Text(k.fingerprint).font(VGTypography.microMono).foregroundColor(.secondary)
                    Spacer()
                    VGCompactButton(
                        title: L("删除", "Remove"),
                        style: .ghost,
                        hoverDestructive: true
                    ) {
                        actions.removeUsageKey(k.account)
                    }
                    .padding(.trailing, -5)
                }
            }
        }
    }

    private func toggle(_ id: String) {
        if expandedCards.contains(id) { expandedCards.remove(id) } else { expandedCards.insert(id) }
    }
}
