import Foundation
import SwiftUI

/// 展示层只读快照；历史归并、定价和日历归桶均由后台完成。
public struct StatsTabView: View {
    public let snapshot: UsageHistory.Snapshot
    public init(snapshot: UsageHistory.Snapshot) { self.snapshot = snapshot }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("vg.heatmapHourly") private var heatmapHourly = false
    @AppStorage("vg.statsRange") private var rangeKey = "all"
    @State private var monthOffset = 0
    @State private var prevMonthHovered = false
    @State private var nextMonthHovered = false

    private var selectedRangeDays: Int? {
        switch rangeKey {
        case "1d": return 1
        case "7d": return 7
        case "30d": return 30
        default: return nil
        }
    }

    private var summary: UsageHistory.RangeSummary {
        UsageHistory.windowSummary(snapshot: snapshot, rangeDays: selectedRangeDays)
    }

    private var modelMixTitle: String {
        switch rangeKey {
        case "1d": return L("今日模型构成", "Today's model mix")
        case "7d": return L("近 7 天模型构成", "7-day model mix")
        case "30d": return L("近 30 天模型构成", "30-day model mix")
        default: return L("全部模型构成", "All-time model mix")
        }
    }

    private var hasRecords: Bool { summary.aggregate.turns > 0 }
    private var isBootLoading: Bool { snapshot.capturedAt == 0 && snapshot.isScanning }
    private var sources: [String] {
        let keys = Set(summary.totalsBySource.keys).union(snapshot.totals.keys)
        return ["Claude", "Codex"] + keys.filter { $0 != "Claude" && $0 != "Codex" }.sorted()
    }

    public var body: some View {
        let s = summary
        VStack(alignment: .leading, spacing: VGSpacing.sectionGap) {
            HStack(spacing: 6) {
                VGSegmentedBar(
                    options: [
                        VGSegmentedOption(value: "1d", label: L("今日", "Today")),
                        VGSegmentedOption(value: "7d", label: L("7天", "7d")),
                        VGSegmentedOption(value: "30d", label: L("30天", "30d")),
                        VGSegmentedOption(value: "all", label: L("全部", "All")),
                    ],
                    selection: $rangeKey,
                    compact: true,
                    ghost: true,
                    equalWidth: false
                )
                Spacer(minLength: 4)
                Text(s.earliestDate.map { L("自 \($0)", "Since \($0)") }
                     ?? (isBootLoading ? L("扫描中…", "Scanning…") : L("无记录", "Empty")))
                    .font(VGTypography.micro)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)

            if snapshot.isScanning || snapshot.capturedAt == 0 {
                Text(L("正在汇总历史（已处理 \(snapshot.processedFiles)/\(snapshot.totalFiles) 个文件）…",
                       "Summarizing history (\(snapshot.processedFiles)/\(snapshot.totalFiles) files)…"))
                    .font(VGTypography.micro)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
            }
            if !snapshot.error.isEmpty {
                Text(snapshot.error)
                    .font(VGTypography.micro)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            metrics
            heatmap
            distribution
            todayModels
            providers

            if snapshot.skippedRecords > 0 {
                Text(L("\(snapshot.skippedRecords) 条记录缺少有效时间或用量，未计入。",
                       "\(snapshot.skippedRecords) records lacked valid timestamps or usage and were skipped."))
                    .font(VGTypography.micro)
                    .foregroundColor(.orange)
                    .padding(.horizontal, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metrics: some View {
        let s = summary
        let cacheRate: Double? = s.aggregate.ctx > 0 ? Double(s.aggregate.cacheRead) / Double(s.aggregate.ctx) : nil
        let cacheHigh = (cacheRate ?? 0) >= 0.80
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: VGSpacing.gridGap), GridItem(.flexible(), spacing: VGSpacing.gridGap)], spacing: VGSpacing.gridGap) {
            metric(L("累计 token", "Total tokens"),
                   hasRecords ? Fmt.tokens(s.aggregate.tokenTotal) : (isBootLoading ? "—" : L("未检测到", "Unavailable")),
                   dotColor: Color(red: 0.35, green: 0.65, blue: 1.0),
                   tip: L("输入（含缓存）+ 输出；仅计 CLI 日志", "Input (including cache) + output; CLI logs only"))
            metric(L("API 等价成本", "API-equivalent cost"),
                   isBootLoading && !hasRecords ? "—" : costText(s.cost),
                   note: snapshot.hasPriceTable && s.unpricedModels > 0 ? L("部分模型未定价", "Some unpriced") : nil,
                   dotColor: Color(red: 0.98, green: 0.62, blue: 0.24),
                   tip: L("仅按本地价目表估算", "Estimated from local price table only"))
            metric(L("活跃天数", "Active days"),
                   hasRecords ? "\(s.activeDays)" : (isBootLoading ? "—" : L("未检测到", "Unavailable")),
                   dotColor: Color(red: 0.62, green: 0.56, blue: 0.98),
                   tip: L("有 token 用量的日历日", "Calendar days with token usage"))
            metric(L("缓存命中率", "Cache hit rate"),
                   cacheRate.map { String(format: "%.1f%%", $0 * 100) } ?? (isBootLoading ? "—" : L("查不到", "Unavailable")),
                   dotColor: Color(red: 0.19, green: 0.82, blue: 0.35),
                   valueColor: cacheHigh ? (scheme == .dark ? Color(red: 0.36, green: 0.86, blue: 0.52) : Color(red: 0.12, green: 0.56, blue: 0.28)) : .primary,
                   tip: L("缓存读取 / 全部输入", "Cache reads / all input"))
        }
    }

    private func metric(_ title: String, _ value: String, note: String? = nil, dotColor: Color, valueColor: Color = .primary, tip: String) -> some View {
        PanelCard(padding: 10, spacing: 4) {
            HStack(spacing: 5) {
                StatusDot(color: dotColor, size: 5)
                Text(title)
                    .font(VGTypography.captionMedium)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundColor(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            if let note {
                Text(note)
                    .font(VGTypography.micro)
                    .foregroundColor(.orange)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .help(tip)
    }

    private func costText(_ value: Double?) -> String {
        guard snapshot.hasPriceTable else { return L("未配置价目表", "No price table") }
        guard let value else { return L("未定价", "Unpriced") }
        return Fmt.currency(value, snapshot.priceCurrency)
    }

    /// 每日强度：默认按月日历（周一开头）；右上角切到「近 7 天 × 24 小时」。
    private var heatmap: some View {
        VGGroupSection(
            heatmapHourly ? L("时段强度 · 近 7 天", "By hour · last 7 days") : L("每日强度 · \(monthTitle)", "Daily intensity · \(monthTitle)"),
            trailing: {
                HStack(spacing: 4) {
                    if !heatmapHourly {
                        Button { monthOffset -= 1 } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 8.5, weight: .semibold))
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.primary.opacity(prevMonthHovered && monthOffset > -11 ? 0.08 : 0)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(VGPressButtonStyle(scale: 0.9))
                        .foregroundColor(.secondary)
                        .disabled(monthOffset <= -11)
                        .onHover { prevMonthHovered = $0 }
                        .accessibilityLabel(L("上个月", "Previous month"))

                        Button { monthOffset = min(0, monthOffset + 1) } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.primary.opacity(nextMonthHovered && monthOffset < 0 ? 0.08 : 0)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(VGPressButtonStyle(scale: 0.9))
                        .foregroundColor(.secondary)
                        .disabled(monthOffset == 0)
                        .onHover { nextMonthHovered = $0 }
                        .accessibilityLabel(L("下个月", "Next month"))
                    }

                    VGSegmentedBar(
                        options: [
                            VGSegmentedOption(value: false, label: L("月历", "Month")),
                            VGSegmentedOption(value: true, label: L("时段", "Hours")),
                        ],
                        selection: $heatmapHourly,
                        compact: true,
                        equalWidth: false
                    )
                }
            }
        ) {
            PanelCard(spacing: 8) {
                Group { if heatmapHourly { hourlyGrid } else { monthGrid } }
                    .frame(height: Self.heatmapHeight)

                HStack(spacing: 3) {
                    Text(heatmapHourly ? L("更早记录仅按天汇总", "Older records are daily only") : maxDayText)
                    Spacer()
                    Text(L("少", "Less"))
                    ForEach(1...5, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(heatColor(level)).frame(width: 7.5, height: 7.5)
                    }
                    Text(L("多", "More"))
                }
                .font(VGTypography.micro)
                .foregroundColor(.secondary)
            }
        }
    }

    static let heatmapHeight: CGFloat = 122

    private func heatColor(_ level: Int) -> Color {
        if level <= 0 {
            return scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.045)
        }
        let idx = min(4, max(0, level - 1))
        if scheme == .dark {
            let alphas = [0.16, 0.28, 0.42, 0.58, 0.74]
            return Color(red: 0.18, green: 0.78, blue: 0.42).opacity(alphas[idx])
        }
        let alphas = [0.15, 0.28, 0.44, 0.62, 0.80]
        return Color(red: 0.12, green: 0.58, blue: 0.30).opacity(alphas[idx])
    }

    private func dayTextColor(grade: Int, future: Bool, isToday: Bool = false) -> Color {
        if future { return .secondary.opacity(0.32) }
        if scheme == .dark {
            if grade >= 4 { return Color.white.opacity(0.96) }
            return isToday ? Color.primary : Color.secondary
        }
        return grade >= 4 ? Color.white.opacity(0.96) : Color.primary.opacity(isToday ? 0.95 : 0.72)
    }

    private var monthStart: Date {
        let cal = Calendar.current
        let first = cal.date(from: cal.dateComponents([.year, .month], from: Date()))!
        return cal.date(byAdding: .month, value: monthOffset, to: first)!
    }

    private var monthTitle: String {
        let c = Calendar.current.dateComponents([.year, .month], from: monthStart)
        return L("\(c.year!) 年 \(c.month!) 月", String(format: "%04d-%02d", c.year!, c.month!))
    }

    private var monthGrid: some View {
        let cal = Calendar.current
        let start = monthStart
        let count = cal.range(of: .day, in: .month, for: start)!.count
        let lead = (cal.component(.weekday, from: start) + 5) % 7
        let cells: [Date?] = Array(repeating: nil, count: lead)
            + (0..<count).map { cal.date(byAdding: .day, value: $0, to: start) }
            + Array(repeating: nil, count: (7 - (lead + count) % 7) % 7)
        let keys = cells.map { $0.map { UsageHistory.dayKey(timestamp: $0.timeIntervalSince1970) } }
        let values = keys.map { $0.flatMap { snapshot.dailyTokens[$0] } ?? 0 }
        let reference = Array(snapshot.dailyTokens.values)
        let grades = Array(UsageHistory.levels(reference + values).suffix(values.count))
        let today = cal.startOfDay(for: Date())
        let heads = [L("一", "Mo"), L("二", "Tu"), L("三", "We"), L("四", "Th"), L("五", "Fr"), L("六", "Sa"), L("日", "Su")]

        return VStack(spacing: 3.5) {
            HStack(spacing: 4) {
                ForEach(0..<7, id: \.self) { i in
                    Text(heads[i]).font(VGTypography.tiny).foregroundColor(.secondary).frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<(cells.count / 7), id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(0..<7, id: \.self) { col in
                        let i = row * 7 + col
                        if let d = cells[i] {
                            let tip = "\(keys[i] ?? "") · \(Fmt.tokens(values[i])) \(L("token", "tokens"))"
                            dayCell(d, today: today, grade: grades[i], tip: tip)
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
        }
    }

    private func dayCell(_ d: Date, today: Date, grade: Int, tip: String) -> some View {
        let future = d > today
        let isToday = d == today
        let fill: Color = future ? (scheme == .dark ? Color.white.opacity(0.018) : Color.black.opacity(0.02)) : heatColor(grade)
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        let todayStroke: Color = scheme == .dark ? Color.white.opacity(0.65) : Color.primary.opacity(0.60)
        return shape
            .fill(fill)
            .overlay(
                shape.strokeBorder(isToday ? todayStroke : Color.clear, lineWidth: isToday ? 1.0 : 0)
            )
            .overlay(
                Text("\(Calendar.current.component(.day, from: d))")
                    .font(VGTypography.tiny.weight(isToday ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundColor(dayTextColor(grade: grade, future: future, isToday: isToday))
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .help(tip)
    }

    private var hourlyGrid: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let dates = (0..<7).map { cal.date(byAdding: .day, value: $0 - 6, to: today)! }
        let keys = dates.map { UsageHistory.dayKey(timestamp: $0.timeIntervalSince1970) }
        let values = keys.flatMap { k in (0..<24).map { snapshot.hourlyTokens["\(k)#\($0)"] ?? 0 } }
        let grades = UsageHistory.levels(values)
        return VStack(spacing: 2.5) {
            HStack(spacing: 2) {
                Text("").frame(width: 42)
                GeometryReader { geo in
                    let gap: CGFloat = 1.5
                    let cellW = max(1, (geo.size.width - gap * 23) / 24)
                    ZStack(alignment: .leading) {
                        ForEach([(0, "00"), (6, "06"), (12, "12"), (18, "18"), (23, "23")], id: \.0) { col, label in
                            let x = CGFloat(col) * (cellW + gap)
                            Text(label)
                                .font(VGTypography.tiny)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                                .offset(x: col == 23 ? max(0, geo.size.width - 13) : max(0, min(geo.size.width - 13, x)))
                        }
                    }
                }
                .frame(height: 11)
            }
            ForEach(0..<7, id: \.self) { row in
                HStack(spacing: 1.5) {
                    Text("\(monthDay(dates[row])) \(weekday(dates[row]))")
                        .font(VGTypography.tiny)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .frame(width: 42, alignment: .leading)
                        .lineLimit(1)
                    ForEach(0..<24, id: \.self) { h in
                        let i = row * 24 + h
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(heatColor(grades[i]))
                            .frame(maxWidth: .infinity)
                            .frame(height: 13.5)
                            .help("\(keys[row]) \(h):00–\(h + 1):00 · \(Fmt.tokens(values[i])) \(L("token", "tokens"))")
                    }
                }
            }
        }
    }

    private var maxDayText: String {
        let cal = Calendar.current
        let n = cal.range(of: .day, in: .month, for: monthStart)!.count
        let visible = Set((0..<n).map { UsageHistory.dayKey(timestamp: cal.date(byAdding: .day, value: $0, to: monthStart)!.timeIntervalSince1970) })
        guard let day = snapshot.dailyTokens.filter({ $0.value > 0 && visible.contains($0.key) }).sorted(by: { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }).first else {
            return L("最多的一天：未检测到", "Top day: unavailable")
        }
        let parts = day.key.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? L("最多的一天：\(parts[1])月\(parts[2])日", "Top day: \(parts[1])-\(parts[2])") : L("最多的一天：\(day.key)", "Top day: \(day.key)")
    }

    private func monthDay(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    private func weekday(_ date: Date) -> String {
        [L("日", "Su"), L("一", "Mo"), L("二", "Tu"), L("三", "We"), L("四", "Th"), L("五", "Fr"), L("六", "Sa")][Calendar.current.component(.weekday, from: date) - 1]
    }

    private var distribution: some View {
        let all = summary.aggregate
        let parts: [(String, Int64, Color)] = [
            (L("新输入", "New input"), all.newInput, .blue),
            (L("输出", "Output"), all.out, .orange),
            (L("缓存", "Cache"), all.cacheTotal, .green)
        ]
        let total = max(1, all.newInput + all.out + all.cacheTotal)
        return VGGroupSection(L("Token 分布", "Token distribution"), trailing: {
            Image(systemName: "info.circle")
                .font(.system(size: 9.5))
                .foregroundColor(.secondary.opacity(0.7))
                .help(L("总数与热力图只算 CLI 日志；经记账代理的 API 调用单列不重复计入。会话数按不同日志文件计，思考包含在输出中。",
                        "Totals and heatmap use CLI logs only. API calls via the accounting proxy are excluded to prevent double counting. Reasoning is included in output.")
                      + (snapshot.cumulativeTurns > 0
                         ? "\n" + L("\(snapshot.cumulativeTurns) 次旧格式 Codex 记录按累计差归桶。",
                                    "\(snapshot.cumulativeTurns) legacy Codex records bucketed by cumulative deltas.")
                         : ""))
        }) {
            PanelCard(spacing: 8) {
                GeometryReader { geo in
                    HStack(spacing: 1.5) {
                        ForEach(parts, id: \.0) { part in
                            if part.1 > 0 {
                                Rectangle()
                                    .fill(part.2.opacity(0.88))
                                    .frame(width: max(3, geo.size.width * CGFloat(Double(part.1) / Double(total))))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                    .clipShape(Capsule())
                }
                .frame(height: 7)

                VStack(spacing: 4) {
                    ForEach(parts, id: \.0) { part in
                        HStack(spacing: 5) {
                            StatusDot(color: part.2, size: 5.5)
                            Text(part.0)
                                .foregroundColor(.secondary)
                            Spacer()
                            if part.0 == L("输出", "Output"), all.think > 0 {
                                Text(L("含思考 \(Fmt.tokens(all.think))", "incl. \(Fmt.tokens(all.think)) think"))
                                    .monospacedDigit()
                                    .foregroundColor(.secondary.opacity(0.8))
                            }
                            Text(hasRecords ? Fmt.tokens(part.1) : (isBootLoading ? "—" : L("未检测到", "N/A")))
                                .font(VGTypography.captionMedium)
                                .monospacedDigit()
                                .foregroundColor(.primary)
                        }
                        .font(VGTypography.caption)
                    }
                }
            }
        }
    }

    private func modelColors(for shown: [UsageHistory.ModelShare]) -> [Color] {
        var usedCounts: [VGBrand: Int] = [:]
        return shown.map { item in
            let brand = VGBrand.detect(from: item.model)
            let n = usedCounts[brand, default: 0]
            usedCounts[brand] = n + 1
            let base = brand.markTint(for: scheme)
            return n == 0 ? base : base.opacity(max(0.45, 1.0 - Double(n) * 0.22))
        }
    }

    private var todayModels: some View {
        let mix = summary.models
        let total = max(1, mix.reduce(Int64(0)) { $0 + $1.usage.tokenTotal })
        let shown = Array(mix.prefix(6))
        let colors = modelColors(for: shown)
        let rest = mix.dropFirst(6).reduce(Int64(0)) { $0 + $1.usage.tokenTotal }
        return VGGroupSection(modelMixTitle, trailing: {
            Image(systemName: "info.circle")
                .font(.system(size: 9.5))
                .foregroundColor(.secondary.opacity(0.7))
                .help(L("按 token 计（输入含缓存 + 输出），不是订阅额度占比：各家额度按模型折算规则不公开。",
                        "By tokens (input including cache + output). Not a share of subscription quota: how plans weight each model is not published."))
        }) {
            PanelCard(spacing: 8) {
                if mix.isEmpty {
                    Text(L("该范围内还没有 CLI 用量", "No CLI usage in this range"))
                        .font(VGTypography.caption)
                        .foregroundColor(.secondary)
                } else {
                    GeometryReader { geo in
                        HStack(spacing: 1.5) {
                            ForEach(Array(shown.enumerated()), id: \.offset) { i, m in
                                Rectangle()
                                    .fill(colors[i].opacity(0.90))
                                    .frame(width: max(3, geo.size.width * CGFloat(Double(m.usage.tokenTotal) / Double(total))))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                        .clipShape(Capsule())
                    }
                    .frame(height: 7)

                    VStack(spacing: 6) {
                        ForEach(Array(shown.enumerated()), id: \.offset) { i, m in
                            let brand = VGBrand.detect(from: m.model)
                            if i > 0 { VGHairline() }
                            VStack(alignment: .leading, spacing: 1.5) {
                                HStack(spacing: 5) {
                                    VGBrandMark(brand: brand, size: 11, tint: colors[i])
                                    Text(m.model == "?" ? L("未知模型", "Unknown model") : Fmt.modelDisplayName(m.model))
                                        .font(VGTypography.captionMedium)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(Fmt.tokens(m.usage.tokenTotal))
                                        .font(VGTypography.captionMedium)
                                        .monospacedDigit()
                                    Text(String(format: "%.0f%%", Double(m.usage.tokenTotal) / Double(total) * 100))
                                        .font(VGTypography.micro)
                                        .monospacedDigit()
                                        .foregroundColor(.secondary)
                                        .frame(width: 28, alignment: .trailing)
                                }
                                Text(L("缓存读 \(Fmt.tokens(m.usage.cacheRead)) · 输出 \(Fmt.tokens(m.usage.out))",
                                       "cache read \(Fmt.tokens(m.usage.cacheRead)) · output \(Fmt.tokens(m.usage.out))"))
                                    .font(VGTypography.micro)
                                    .monospacedDigit()
                                    .foregroundColor(.secondary)
                                    .padding(.leading, 16)
                            }
                        }
                    }

                    if rest > 0 {
                        Text(L("其他 \(mix.count - shown.count) 个模型 \(Fmt.tokens(rest))",
                               "\(mix.count - shown.count) other models \(Fmt.tokens(rest))"))
                            .font(VGTypography.micro)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    private var providers: some View {
        let s = summary
        return VGGroupSection(L("按来源", "By source")) {
            PanelCard(spacing: 8) {
                ForEach(Array(sources.enumerated()), id: \.element) { idx, source in
                    if idx > 0 { VGHairline() }
                    if let totals = s.totalsBySource[source] {
                        providerRow(source, totals, summary: s)
                    } else {
                        HStack(spacing: 6) {
                            VGBrandBadge(name: source, size: 15)
                            Text(source).font(VGTypography.captionSemibold)
                            Spacer()
                            Text(snapshot.sourceNotes[source] ?? (snapshot.isScanning ? L("汇总中…", "Scanning…") : L("无记录", "No records")))
                                .font(VGTypography.micro)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                VGHairline()
                HStack(spacing: 6) {
                    HStack(spacing: -3) {
                        VGBrandBadge(name: "Grok", size: 14)
                        VGBrandBadge(name: "Gemini", size: 14)
                    }
                    Text("Grok / Gemini").font(VGTypography.captionMedium).foregroundColor(.secondary)
                    Spacer()
                    Text(L("本地无 token 统计", "No local token stats"))
                        .font(VGTypography.micro)
                        .foregroundColor(.secondary.opacity(0.8))
                }
            }
        }
    }

    private func providerRow(_ source: String, _ totals: UsageHistory.Totals, summary s: UsageHistory.RangeSummary) -> some View {
        let ratio = s.cliTokenTotal > 0 ? Double(totals.tokenTotal) / Double(s.cliTokenTotal) : 0
        let brand = VGBrand.detect(from: source)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                VGBrandBadge(name: source, size: 15)
                Text(source).font(VGTypography.captionSemibold)
                Spacer()
                Text(Fmt.tokens(totals.tokenTotal))
                    .font(VGTypography.body)
                    .monospacedDigit()
                Text(UsageHistory.isProxySource(source) ? L("不计总数", "Excluded") : String(format: "%.1f%%", ratio * 100))
                    .font(VGTypography.micro)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
            LinearMeterBar(value: ratio, color: brand.markTint(for: scheme), height: 4, minFillFraction: 0.01)
            HStack {
                Text(L("\(totals.sessions) 会话 · \(totals.turns) 请求", "\(totals.sessions) sessions · \(totals.turns) requests"))
                    .monospacedDigit()
                Spacer()
                Text(costText(s.costBySource[source]))
                    .monospacedDigit()
            }
            .font(VGTypography.micro)
            .foregroundColor(.secondary)
            if snapshot.hasPriceTable, s.unpricedBySource[source, default: 0] > 0 {
                Text(L("部分模型未定价", "Some models unpriced")).font(VGTypography.micro).foregroundColor(.orange)
            }
            if let note = snapshot.sourceNotes[source] {
                Text(note).font(VGTypography.micro).foregroundColor(.secondary)
            }
        }
    }
}
