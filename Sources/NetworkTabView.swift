import Foundation
import SwiftUI

/// 网络页只接收缓存快照；所有采集都由 NetworkScanner 后台队列完成。
/// 顶部刷新按钮统一收口到 DashboardView 顶栏，避免重复控件。
public struct NetworkTabView: View {
    public let snapshot: NetworkSnapshot
    public let onRetest: () -> Void
    public let width: CGFloat?
    public let nowTS: TimeInterval

    @State private var copied = false
    @State private var copyHovered = false
    @State private var copyTask: Task<Void, Never>? = nil

    public init(snapshot: NetworkSnapshot, onRetest: @escaping () -> Void = {}, width: CGFloat? = nil,
                nowTS: TimeInterval = Date().timeIntervalSince1970) {
        self.snapshot = snapshot
        self.onRetest = onRetest
        self.width = width
        self.nowTS = nowTS
    }

    /// 脱敏网络快照文本（所有 IPv4/IPv6 均经 `Diagnostics.maskedIP` 掩码，可安全贴进 Issue）
    public static func sanitizedSummary(snapshot: NetworkSnapshot, nowTS: TimeInterval = Date().timeIntervalSince1970) -> String {
        var lines: [String] = []
        let good = snapshot.aiExits.filter { !$0.isGemini && !$0.ip.isEmpty && $0.error.isEmpty }
        lines.append("VibeGauge Network Snapshot")
        for item in snapshot.aiExits {
            if item.isGemini {
                lines.append("- \(item.name): \(item.detailText.isEmpty ? "pending" : Diagnostics.maskedHost(item.detailText))")
            } else if !item.error.isEmpty {
                lines.append("- \(item.name): error (\(Diagnostics.maskedHost(item.error)))")
            } else if !item.ip.isEmpty {
                let age = item.capturedAt > 0 ? ", \(max(0, Int(nowTS - item.capturedAt)))s ago" : ""
                lines.append("- \(item.name): \(Diagnostics.maskedIP(item.ip)) · \(item.loc.isEmpty ? "?" : item.loc) · \(item.colo.isEmpty ? "?" : item.colo) · \(item.latencyMS)ms\(age)")
            } else {
                lines.append("- \(item.name): unavailable")
            }
        }
        if !snapshot.proxy.error.isEmpty {
            lines.append("Proxy: \(Diagnostics.maskedHost(snapshot.proxy.error))")
        } else {
            lines.append("Proxy: \(snapshot.proxy.running ? "running" : "stopped") \(snapshot.proxy.version) (\(snapshot.proxy.groups.count) groups)")
        }
        let gw = snapshot.local.gateway.isEmpty ? "unavailable" : Diagnostics.maskedIP(snapshot.local.gateway)
        let ip4 = snapshot.local.ipv4.isEmpty ? "unavailable" : Diagnostics.maskedIP(snapshot.local.ipv4)
        let dns = snapshot.local.dnsServers.isEmpty ? "unavailable" : snapshot.local.dnsServers.map(Diagnostics.maskedIP).joined(separator: ", ")
        lines.append("Local: \(snapshot.local.interfaceName.isEmpty ? "?" : snapshot.local.interfaceName) · gw \(gw) · ipv4 \(ip4) · dns \(dns)")
        lines.append("Leaks: IPv6=\(snapshot.leak.ipv6Message) | DNS=\(snapshot.leak.dnsVerdict.localizedDescription) | ok_exits=\(good.count)")
        return lines.joined(separator: "\n")
    }

    private var traceExits: [AIExitStatus] { snapshot.aiExits.filter { !$0.isGemini } }

    private var isMismatched: Bool {
        let good = traceExits.filter { !$0.ip.isEmpty && $0.error.isEmpty }
        return Dictionary(grouping: good, by: { "\($0.ip)|\($0.loc)" }).count > 1
    }

    private var hasValidExit: Bool {
        traceExits.contains { !$0.ip.isEmpty && $0.error.isEmpty }
    }

    private var exitSummary: String {
        let good = traceExits.filter { !$0.ip.isEmpty && $0.error.isEmpty }
        guard !good.isEmpty else { return L("出口暂不可用：查不到 AI trace", "Egress unavailable: no AI trace") }
        let groups = Dictionary(grouping: good, by: { "\($0.ip)|\($0.loc)" })
        if groups.count == 1 {
            let loc = good[0].loc.isEmpty ? L("国家未知", "country unknown") : good[0].loc
            return L("\(good.count) 家 AI 同一出口 · \(loc)",
                     "\(good.count) AI tools share one egress · \(loc)")
        }
        let places = good.map {
            "\($0.name.replacingOccurrences(of: "/Codex", with: "")) \($0.loc.isEmpty ? L("未知", "unknown") : $0.loc)"
        }.joined(separator: " / ")
        return L("出口不一致：\(places)", "Mismatched egress: \(places)")
    }

    private var sharedExitInfo: (ip: String, detail: String)? {
        guard !isMismatched, hasValidExit else { return nil }
        let good = traceExits.filter { !$0.ip.isEmpty && $0.error.isEmpty }
        guard good.count == traceExits.count,
              good.allSatisfy({ !$0.changed && $0.error.isEmpty }),
              let first = good.first else { return nil }
        let locColo = [first.loc, first.colo].filter { !$0.isEmpty }.joined(separator: " ")
        return (first.ip, locColo)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: VGSpacing.sectionGap) {
            PanelCard(padding: 9, spacing: 0, tint: !hasValidExit ? nil : (isMismatched ? .orange : .green)) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: !hasValidExit ? "questionmark.circle.fill" : (isMismatched ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(!hasValidExit ? .secondary : (isMismatched ? .orange : .green))
                    Text(exitSummary)
                        .font(VGTypography.captionSemibold)
                        .foregroundColor(isMismatched ? .orange : .primary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button {
                        let text = Self.sanitizedSummary(snapshot: snapshot, nowTS: nowTS)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copyTask?.cancel()
                        withAnimation(VGMotion.press) { copied = true }
                        copyTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            guard !Task.isCancelled else { return }
                            withAnimation(VGMotion.press) { copied = false }
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(copied ? .green : (copyHovered ? .primary : .secondary))
                            .frame(width: 20, height: 20)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(copyHovered ? 0.09 : 0)))
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(VGPressButtonStyle(scale: 0.9))
                    .onHover { copyHovered = $0 }
                    .help(L("复制脱敏网络快照（IP 已打码）", "Copy redacted network snapshot (IPs masked)"))
                    .accessibilityLabel(L("复制脱敏网络快照", "Copy redacted network snapshot"))
                }
                .padding(.horizontal, 2)
            }

            leakStatusTiles

            VGGroupSection(L("AI 出口", "AI egress"), trailing: {
                HStack(spacing: 5) {
                    if let shared = sharedExitInfo {
                        Text(shared.detail.isEmpty ? shared.ip : "\(shared.ip) · \(shared.detail)")
                            .font(VGTypography.microMono)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                    Image(systemName: "info.circle")
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary.opacity(0.7))
                        .help(L("以上是本 App 访问这些域名时的出口；终端里的 CLI 若另设代理或按进程分流，实际出口可能不同。",
                                "Egress as seen by this app; CLIs with their own proxy settings or per-app routing may exit elsewhere."))
                }
            }) {
                PanelCard(spacing: 7) { aiExitSection }
            }

            VGGroupSection(L("代理内核", "Proxy core")) {
                PanelCard(spacing: 7) { proxySection }
            }

            VGGroupSection(L("本机网络", "Local network")) {
                PanelCard(spacing: 6) { localSection }
            }
        }
        .frame(maxWidth: width ?? .infinity, alignment: .leading)
    }

    private var leakStatusTiles: some View {
        let ipv6Clean = stripTrailingGlyphs(snapshot.leak.ipv6Message)
        let ipv6Short = compactLeakLabel(ipv6Clean)
        let ipv6Full = ipv6Clean + (snapshot.leak.ipv6Country.isEmpty ? "" : " · \(snapshot.leak.ipv6Country)")
        let dnsOK: Bool? = snapshot.leak.dnsVerdict == .proxyOK ? true : (snapshot.leak.dnsVerdict == .domesticWarning ? false : nil)
        let dnsClean = stripTrailingGlyphs(snapshot.leak.dnsVerdict.localizedDescription)
        let dnsShort = compactLeakLabel(dnsClean)
        let cols = [GridItem(.flexible(), spacing: VGSpacing.gridGap), GridItem(.flexible(), spacing: VGSpacing.gridGap)]

        return LazyVGrid(columns: cols, spacing: VGSpacing.gridGap) {
            PanelCard(padding: 9, spacing: 3, tint: snapshot.leak.ipv6Blocked == false ? .orange : nil) {
                Text("IPv6")
                    .font(VGTypography.tiny.weight(.semibold))
                    .foregroundColor(.secondary)
                HStack(alignment: .center, spacing: 5) {
                    leakIcon(ok: snapshot.leak.ipv6Blocked)
                    Text(ipv6Short)
                        .font(VGTypography.captionMedium)
                        .foregroundColor(snapshot.leak.ipv6Blocked == false ? .orange : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .frame(height: 15, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .help(ipv6Full)
            .accessibilityElement(children: .combine)

            PanelCard(padding: 9, spacing: 3, tint: dnsOK == false ? .orange : nil) {
                Text("DNS")
                    .font(VGTypography.tiny.weight(.semibold))
                    .foregroundColor(.secondary)
                HStack(alignment: .center, spacing: 5) {
                    leakIcon(ok: dnsOK)
                    Text(dnsShort)
                        .font(VGTypography.captionMedium)
                        .foregroundColor(dnsOK == false ? .orange : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .frame(height: 15, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .help(dnsClean)
            .accessibilityElement(children: .combine)
        }
    }

    private var aiExitSection: some View {
        let compactShared = sharedExitInfo != nil
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(snapshot.aiExits.enumerated()), id: \.element.id) { idx, item in
                if idx > 0 { VGHairline() }
                if compactShared && !item.isGemini {
                    let timing = [
                        item.latencyMS > 0 ? "\(item.latencyMS)ms" : "—",
                        item.capturedAt > 0 ? Fmt.agoShort(max(0, Int(nowTS - item.capturedAt))) : ""
                    ].filter { !$0.isEmpty }.joined(separator: " · ")
                    HStack(spacing: 7) {
                        VGBrandBadge(name: item.name, size: 16)
                        Text(item.name)
                            .font(VGTypography.captionSemibold)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(timing)
                            .font(VGTypography.micro)
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                    .help("\(item.ip) · \(exitDetailLine(item))")
                    .accessibilityElement(children: .combine)
                } else {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(alignment: .center, spacing: 6) {
                            VGBrandBadge(name: item.name, size: 16)
                            Text(item.name)
                                .font(VGTypography.captionSemibold)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            if item.changed {
                                StatusBadge(text: L("变过", "Changed"), color: .orange)
                                    .help(L("旧 IP：\(item.previousIP) → 新 IP：\(item.changedNewIP.isEmpty ? item.ip : item.changedNewIP) · \(item.previousAt > 0 ? Fmt.dateText(item.previousAt) : "时间未知")",
                                            "Old IP: \(item.previousIP) → new IP: \(item.changedNewIP.isEmpty ? item.ip : item.changedNewIP) · \(item.previousAt > 0 ? Fmt.dateText(item.previousAt) : "time unknown")"))
                            }

                            if item.isGemini {
                                Text(L("按活动连接", "Active connections"))
                                    .font(VGTypography.micro)
                                    .foregroundColor(.secondary)
                            } else if !item.error.isEmpty {
                                Text(L("查不到", "Unavailable"))
                                    .font(VGTypography.micro)
                                    .foregroundColor(.orange)
                                    .help(item.error)
                            } else {
                                Text(item.ip.isEmpty ? L("查不到", "Unavailable") : item.ip)
                                    .font(VGTypography.microMono)
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(item.ip.isEmpty ? L("未检测到出口 IP", "No egress IP detected") : item.ip)
                            }
                        }

                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(exitDetailLine(item))
                                .font(VGTypography.micro)
                                .foregroundColor(!item.error.isEmpty ? .orange : .secondary)
                                .lineLimit(1)
                                .help(!item.error.isEmpty ? item.error : item.detailText)

                            Spacer(minLength: 4)

                            if !item.isGemini {
                                let timing = [
                                    item.latencyMS > 0 ? "\(item.latencyMS)ms" : "—",
                                    item.capturedAt > 0 ? Fmt.agoShort(max(0, Int(nowTS - item.capturedAt))) : ""
                                ].filter { !$0.isEmpty }.joined(separator: " · ")
                                Text(timing)
                                    .font(VGTypography.micro)
                                    .monospacedDigit()
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if traceExits.allSatisfy({ $0.capturedAt == 0 }) {
                Text(L("等待后台采集…", "Waiting for background collection…"))
                    .font(VGTypography.micro)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func exitDetailLine(_ item: AIExitStatus) -> String {
        if !item.error.isEmpty { return item.error }
        if item.isGemini {
            return item.detailText.isEmpty ? L("等待连接表采集", "Waiting for connection table") : item.detailText
        }
        return "\(item.loc.isEmpty ? "—" : item.loc) · \(item.colo.isEmpty ? "—" : item.colo)"
    }

    private var proxySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !snapshot.proxy.error.isEmpty {
                Text(snapshot.proxy.error).font(VGTypography.caption).foregroundColor(.secondary)
            } else {
                HStack(spacing: 5) {
                    StatusDot(color: snapshot.proxy.running ? .green : .secondary.opacity(0.4), size: 5.5)
                    Text(snapshot.proxy.running ? L("运行中", "Running") : L("未检测到", "Unavailable"))
                        .font(VGTypography.captionSemibold)
                        .foregroundColor(snapshot.proxy.running ? .green : .secondary)
                    if !snapshot.proxy.version.isEmpty {
                        Text("· \(snapshot.proxy.version)")
                            .font(VGTypography.micro)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
                if !snapshot.proxy.groups.isEmpty {
                    VGHairline()
                    ForEach(Array(snapshot.proxy.groups.enumerated()), id: \.element.id) { idx, group in
                        if idx > 0 { VGHairline() }
                        VGKeyValueRow(
                            label: "\(group.name) · \(group.type)",
                            value: group.now.isEmpty ? L("未选择", "Not selected") : group.now,
                            mono: true
                        )
                    }
                }
                let activeConns = snapshot.proxy.connections.filter { $0.count > 0 }
                if !activeConns.isEmpty {
                    VGHairline()
                    ForEach(activeConns) { c in
                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 5) {
                                Text(c.name).font(VGTypography.captionMedium)
                                Text(L("\(c.count) 连接", "\(c.count) conns"))
                                    .font(VGTypography.micro)
                                    .monospacedDigit()
                                    .foregroundColor(.secondary)
                                Spacer()
                                if !c.chains.isEmpty {
                                    Text(c.chains.joined(separator: L("、", ", ")))
                                        .font(VGTypography.micro)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            if !c.rules.isEmpty {
                                Text(c.rules.joined(separator: " / "))
                                    .font(VGTypography.microMono)
                                    .foregroundColor(.secondary.opacity(0.8))
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
    }

    private var localSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            VGKeyValueRow(
                label: L("默认路由", "Gateway"),
                value: snapshot.local.gateway.isEmpty ? L("查不到", "Unavailable") : "\(snapshot.local.gateway) · \(snapshot.local.interfaceName)",
                mono: true
            )
            VGHairline()
            VGKeyValueRow(
                label: "IPv4",
                value: snapshot.local.ipv4.isEmpty ? L("未检测到", "Unavailable") : snapshot.local.ipv4,
                mono: true
            )
            VGHairline()
            VGKeyValueRow(
                label: "IPv6",
                value: snapshot.local.ipv6.isEmpty ? L("未检测到 global IPv6", "No global IPv6") : snapshot.local.ipv6,
                mono: !snapshot.local.ipv6.isEmpty,
                valueColor: snapshot.local.ipv6.isEmpty ? .secondary : .primary
            )
            VGHairline()
            VGKeyValueRow(
                label: "DNS",
                value: snapshot.local.dnsServers.isEmpty ? L("查不到", "Unavailable") : snapshot.local.dnsServers.joined(separator: ", "),
                mono: true
            )
            if !snapshot.local.wifiName.isEmpty {
                VGHairline()
                VGKeyValueRow(label: "Wi-Fi", value: snapshot.local.wifiName)
            }
            if !snapshot.local.tailscaleIP.isEmpty {
                VGHairline()
                VGKeyValueRow(label: "Tailscale", value: snapshot.local.tailscaleIP, mono: true)
            }
            VGHairline()
            VGKeyValueRow(
                label: L("实时速率", "Live rate"),
                value: (snapshot.local.downloadBPS != nil && snapshot.local.uploadBPS != nil)
                    ? "↓ \(formatRate(snapshot.local.downloadBPS!))  ↑ \(formatRate(snapshot.local.uploadBPS!))"
                    : L("采样不足", "Insufficient samples"),
                mono: true
            )
        }
    }

    private func leakIcon(ok: Bool?) -> some View {
        switch ok {
        case true:
            return Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 10.5))
                .foregroundColor(.green)
        case false:
            return Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5))
                .foregroundColor(.orange)
        case nil:
            return Image(systemName: "questionmark.circle")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
        }
    }

    private func stripTrailingGlyphs(_ text: String) -> String {
        var out = text.trimmingCharacters(in: .whitespaces)
        for suffix in ["✓", "⚠️", "⚠︎", "⚠"] {
            if out.hasSuffix(suffix) {
                out = String(out.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return out
    }

    private func compactLeakLabel(_ text: String) -> String {
        var out = text.trimmingCharacters(in: .whitespaces)
        if let idx = out.firstIndex(of: "（") {
            out = String(out[..<idx]).trimmingCharacters(in: .whitespaces)
        } else if let idx = out.firstIndex(of: "(") {
            out = String(out[..<idx]).trimmingCharacters(in: .whitespaces)
        }
        return out.isEmpty ? text : out
    }

    private func formatRate(_ bytes: Double) -> String {
        if bytes >= 1_000_000 { return String(format: "%.1f MB/s", bytes / 1_000_000) }
        if bytes >= 1_000 { return String(format: "%.1f KB/s", bytes / 1_000) }
        return String(format: "%.0f B/s", bytes)
    }
}
