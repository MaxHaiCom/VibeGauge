import SwiftUI

/// 菜单栏内的紧凑 AI 进程内存明细。默认折叠，压力与 Swap 由外层硬件卡统一展示；
/// 展开后列出按项目归组的会话与重复 MCP 服务，尊重 Reduce Motion。
internal struct AIMemoryView: View {
    let snapshot: AIMemorySnapshot
    var onLayoutChange: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var showAll = false
    @State private var hovered = false

    init(snapshot: AIMemorySnapshot, onLayoutChange: (() -> Void)? = nil) {
        self.snapshot = snapshot
        self.onLayoutChange = onLayoutChange
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if reduceMotion {
                    expanded.toggle()
                } else {
                    withAnimation(VGMotion.disclosure) { expanded.toggle() }
                }
                onLayoutChange?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { onLayoutChange?() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                    Text(L("AI 进程内存", "AI process memory"))
                        .font(VGTypography.captionMedium)
                        .foregroundColor(.primary)
                    Spacer(minLength: 4)
                    Text(sessionSummary)
                        .font(VGTypography.micro)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(.secondary.opacity(hovered ? 0.9 : 0.6))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(hovered ? 0.055 : 0))
                        .padding(.horizontal, -4)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(VGPressButtonStyle(scale: 0.99))
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : VGMotion.hover, value: hovered)
            .accessibilityLabel(L("展开或收起 AI 进程内存明细", "Toggle AI process memory details"))
            .help(L("驻留量（RSS）仅计物理 RAM，足迹（footprint）含压缩与换出，两者不可相加。",
                    "RSS counts resident RAM only; footprint includes compressed and paged memory. Do not add them."))

            if expanded {
                expandedBody
                    .transition(.opacity)
            }
        }
    }

    private var sessionSummary: String {
        if snapshot.sessions.isEmpty && snapshot.mcpDuplicates.isEmpty {
            return L("暂无会话", "No sessions")
        }
        if snapshot.mcpDuplicates.isEmpty {
            return L("\(snapshot.sessions.count) 会话", "\(snapshot.sessions.count) sessions")
        }
        return L("\(snapshot.sessions.count) 会话 · \(snapshot.mcpDuplicates.count) 重复",
                 "\(snapshot.sessions.count) sessions · \(snapshot.mcpDuplicates.count) dup")
    }

    @ViewBuilder
    private var expandedBody: some View {
        if snapshot.sessions.isEmpty && snapshot.mcpDuplicates.isEmpty {
            Text(L("暂无 Claude / Codex / Gemini / Grok / Kimi 进程",
                   "No Claude / Codex / Gemini / Grok / Kimi processes"))
                .font(VGTypography.micro)
                .foregroundColor(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                let shownSessions = Array(snapshot.sessions.prefix(showAll ? snapshot.sessions.count : 5))
                ForEach(Array(shownSessions.enumerated()), id: \.element.id) { idx, session in
                    if idx > 0 { VGHairline() }
                    sessionRow(session)
                }

                if !snapshot.mcpDuplicates.isEmpty {
                    VGHairline()
                    ForEach(Array(snapshot.mcpDuplicates.prefix(showAll ? snapshot.mcpDuplicates.count : 3))) { duplicate in
                        duplicateRow(duplicate)
                    }
                }

                if let toggleLabel = showAllLabel {
                    Button(toggleLabel) {
                        if reduceMotion {
                            showAll.toggle()
                        } else {
                            withAnimation(VGMotion.disclosure) { showAll.toggle() }
                        }
                        onLayoutChange?()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { onLayoutChange?() }
                    }
                    .buttonStyle(VGPressButtonStyle(scale: 0.97))
                    .foregroundColor(.accentColor)
                    .font(VGTypography.microMedium)
                }

                Text(L("驻留量仅计 RAM，足迹含压缩等占用，两者不可相加。",
                       "RSS is resident RAM only; footprint includes compression. Do not add."))
                    .font(VGTypography.micro)
                    .foregroundColor(.secondary.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var showAllLabel: String? {
        let hasMoreSessions = snapshot.sessions.count > 5
        let hasMoreDups = snapshot.mcpDuplicates.count > 3
        guard hasMoreSessions || hasMoreDups else { return nil }
        if showAll { return L("收起明细", "Show less") }
        if hasMoreSessions && hasMoreDups {
            return L("展开全部会话及重复工具", "Show all sessions & duplicates")
        }
        if hasMoreSessions {
            return L("展开全部会话（共 \(snapshot.sessions.count) 个）", "Show all \(snapshot.sessions.count) sessions")
        }
        return L("展开全部重复工具（共 \(snapshot.mcpDuplicates.count) 项）", "Show all \(snapshot.mcpDuplicates.count) duplicates")
    }

    private func sessionRow(_ session: AIMemorySession) -> some View {
        let folder = (session.cwd as NSString).lastPathComponent
        let title = folder.isEmpty ? "#\(session.pid)" : folder
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(session.kind)
                    .font(VGTypography.microSemibold)
                Text("\(title) · \(L("\(session.processes.count) 进程", "\(session.processes.count) procs"))")
                    .font(VGTypography.micro)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Text(memoryText(rssMB: session.rssMB, footprintMB: session.physicalFootprintMB))
                    .font(VGTypography.microMono)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .fixedSize()
            }
            .help(session.cwd.isEmpty ? "PID \(session.pid)" : "\(session.cwd) · PID \(session.pid)")

            let abnormal = session.processes.filter(\.abnormalGrowth).prefix(2)
            if !abnormal.isEmpty {
                Text(L("短时增长：", "Spike: ") + abnormal.map { "PID \($0.pid) +\(formatMB($0.growthMB ?? 0))" }.joined(separator: ", "))
                    .font(VGTypography.micro)
                    .foregroundColor(.orange)
                    .lineLimit(1)
            }
        }
    }

    private func duplicateRow(_ duplicate: AIMCPDuplicate) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 8.5))
                .foregroundColor(.orange)
            Text(verbatim: "#\(duplicate.sessionPID) · \(duplicate.tool)")
                .font(VGTypography.micro)
                .lineLimit(1)
            Spacer()
            let active = duplicate.branches.filter(\.running).count
            let idle = duplicate.branches.count - active
            Text(L("\(active) 运行 · \(idle) 待命", "\(active) active · \(idle) idle"))
                .font(VGTypography.microMono)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }

    private func memoryText(rssMB: Double, footprintMB: Double?) -> String {
        let rss = L("驻留 \(formatMB(rssMB))", "RSS \(formatMB(rssMB))")
        guard let footprint = footprintMB else { return rss }
        return "\(rss) · \(L("足迹", "FP")) \(formatMB(footprint))"
    }

    private func formatMB(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "—" }
        return value >= 1024 ? String(format: "%.1fG", value / 1024) : String(format: "%.0fM", value)
    }
}
