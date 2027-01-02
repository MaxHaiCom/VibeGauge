import SwiftUI

struct SystemTabView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let report: ScanReport
    let actions: PanelActions
    let isDemo: Bool
    @Binding var autoCleanOn: Bool
    @Binding var launchAtLoginOn: Bool
    @Binding var notifyOn: Bool
    @Binding var exitNotifyOn: Bool
    @Binding var quietHoursOn: Bool
    @Binding var updateCheckOn: Bool
    @Binding var quietStart: Int
    @Binding var quietEnd: Int

    @State private var launchAtLoginOptimistic: Bool? = nil
    @State private var claudeBridgeOptimistic: Bool? = nil
    @State private var agyBridgeOptimistic: Bool? = nil
    @State private var hooksOptimistic: Bool? = nil
    @State private var codexRemoteMergeOn: Bool = ProcessScanner.shared.codexRemoteMergeEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: VGSpacing.sectionGap) {
            actionSection
            hardwareSection
            diskSection
            settingsSection
        }
    }

    // MARK: 清理动作
    @ViewBuilder
    private var actionSection: some View {
        if report.totalOrphanCount > 0 || report.npxCacheMB > 100 {
            PanelCard(padding: 9, spacing: 6) {
                if report.totalOrphanCount > 0 {
                    HStack(spacing: 7) {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.red)
                            .frame(width: 18, height: 18)
                            .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Color.red.opacity(0.14)))
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(L("断链 AI 残留", "Orphaned AI"))
                                .font(VGTypography.captionSemibold)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Text(L("· \(report.totalOrphanCount) 个进程", "· \(report.totalOrphanCount) procs"))
                                .font(VGTypography.micro)
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        VGCompactButton(
                            title: L("清理 \(sizeText(report.totalOrphanMemMB))", "Reap \(sizeText(report.totalOrphanMemMB))"),
                            style: .destructive,
                            minWidth: 74
                        ) {
                            actions.cleanOrphans(report.orphans)
                        }
                    }
                    .frame(minHeight: 24)
                }

                if report.totalOrphanCount > 0 && report.npxCacheMB > 100 {
                    VGHairline()
                }

                if report.npxCacheMB > 100 {
                    HStack(spacing: 7) {
                        Image(systemName: "archivebox.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 18, height: 18)
                            .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(VGPalette.neutralPillFill(scheme)))
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(L("NPX 临时缓存", "NPX cache"))
                                .font(VGTypography.captionSemibold)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Text(L("· 工具包", "· packages"))
                                .font(VGTypography.micro)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        VGCompactButton(
                            title: L("清理 \(sizeText(report.npxCacheMB))", "Clean \(sizeText(report.npxCacheMB))"),
                            style: .neutral,
                            minWidth: 74,
                            action: actions.cleanNPX
                        )
                    }
                    .frame(minHeight: 24)
                }
            }
        } else if report.totalMemoryGB > 0 {
            PanelCard(padding: 9, spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.green)
                    Text(L("AI 与系统运行环境健康，暂无残留进程", "AI and system runtime are healthy; no leftover processes"))
                        .font(VGTypography.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
            }
        }
    }

    // MARK: 硬件与内存
    private var hardwareSection: some View {
        let memLoading = report.totalMemoryGB <= 0
        let memUnavailable = !memLoading && !report.memoryFreeValid
        let diskLoading = report.diskTotalGB <= 0
        let memColor = memUnavailable ? Color.secondary : VGPalette.memoryColor(freePct: report.freePercentage, scheme: scheme)
        let diskUsedPct = diskLoading ? 0 : (100.0 - report.diskFreePct)
        let diskColor = VGPalette.diskColor(usedPct: diskUsedPct, scheme: scheme)

        return VGGroupSection(L("系统物理硬件", "Hardware"), trailing: {
            Text(L("发热: \(report.thermalStateString)", "Thermal: \(report.thermalStateString)"))
                .font(VGTypography.microMedium)
                .foregroundColor(report.thermalStateString == L("正常", "Normal") ? .secondary : .orange)
        }) {
            VStack(spacing: VGSpacing.gridGap) {
                let cols = [GridItem(.flexible(), spacing: VGSpacing.gridGap), GridItem(.flexible(), spacing: VGSpacing.gridGap)]
                LazyVGrid(columns: cols, spacing: VGSpacing.gridGap) {
                    // 内存 Bento 瓷砖
                    PanelCard(padding: 11, spacing: 6) {
                        HStack(spacing: 4) {
                            Text(L("内存", "Memory")).font(VGTypography.captionSemibold).foregroundColor(.secondary)
                            Spacer(minLength: 2)
                            if report.aiMemory.pressure != .unknown {
                                StatusBadge(text: report.aiMemory.pressure.shortLabel, color: pressureColor(report.aiMemory.pressure))
                            }
                        }
                        .frame(height: 16, alignment: .center)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            VGPercentText(
                                pct: report.freePercentage,
                                awaiting: memLoading || memUnavailable,
                                digitSize: 20,
                                color: !memLoading && !memUnavailable && report.freePercentage <= 15 ? memColor : .primary
                            )
                            Text(L("可用", "free"))
                                .font(VGTypography.tiny)
                                .foregroundColor(.secondary)
                        }
                        LinearMeterBar(
                            value: (memLoading || memUnavailable) ? 0 : max(0, min(1, 1.0 - Double(report.freePercentage) / 100.0)),
                            color: memColor,
                            height: 5,
                            gradient: (!memLoading && !memUnavailable && report.freePercentage > 25)
                                ? LinearGradient(colors: [Color(red: 0.19, green: 0.82, blue: 0.35), Color(red: 0.35, green: 0.78, blue: 1.0)], startPoint: .leading, endPoint: .trailing)
                                : nil
                        )
                        Text(memLoading ? L("扫描中…", "Scanning…")
                             : (memUnavailable ? L("暂不可用", "Unavailable")
                                : String(format: "%.1f / %.1f GB", report.usedMemoryGB, report.totalMemoryGB)))
                            .font(VGTypography.micro)
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    // 磁盘 Bento 瓷砖
                    PanelCard(padding: 11, spacing: 6) {
                        HStack(spacing: 4) {
                            Text(L("磁盘", "Disk")).font(VGTypography.captionSemibold).foregroundColor(.secondary)
                            Spacer(minLength: 2)
                        }
                        .frame(height: 16, alignment: .center)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            VGPercentText(
                                pct: Int(report.diskFreePct.rounded()),
                                awaiting: diskLoading,
                                digitSize: 20,
                                color: !diskLoading && diskUsedPct >= 90 ? diskColor : .primary
                            )
                            Text(L("剩余", "free"))
                                .font(VGTypography.tiny)
                                .foregroundColor(.secondary)
                        }
                        LinearMeterBar(
                            value: diskLoading ? 0 : max(0, min(1, (report.diskTotalGB - report.diskFreeGB) / report.diskTotalGB)),
                            color: diskColor,
                            height: 5,
                            gradient: (!diskLoading && diskUsedPct < 90)
                                ? LinearGradient(colors: [Color(red: 0.35, green: 0.78, blue: 1.0), Color(red: 0.37, green: 0.36, blue: 0.90)], startPoint: .leading, endPoint: .trailing)
                                : nil
                        )
                        Text(diskLoading ? L("扫描中…", "Scanning…")
                             : String(format: "%.1f / %.1f GB", report.diskFreeGB, report.diskTotalGB))
                            .font(VGTypography.micro)
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }

                PanelCard(spacing: 7) {
                    AIMemoryView(snapshot: report.aiMemory, onLayoutChange: actions.relayout)

                    VGHairline()

                    VStack(spacing: 5) {
                        VGKeyValueRow(
                            label: L("压缩 / Swap", "Compressed / Swap"),
                            value: memLoading
                                ? L("读取中…", "Reading…")
                                : {
                                    let compStr = report.compressorGB > 1.0
                                        ? String(format: "%.2f GB", report.compressorGB)
                                        : "\(Int(report.compressorGB * 1024)) MB"
                                    return "\(compStr) · \(swapLine)"
                                }(),
                            mono: true
                        )
                        VGKeyValueRow(
                            label: L("CPU 负载", "CPU load"),
                            value: String(format: "%.2f (1m) · %.2f (5m)", report.loadAvg1m, report.loadAvg5m),
                            mono: true
                        )
                        VGKeyValueRow(
                            label: L("活跃 MCP", "Active MCP"),
                            value: L("\(report.activeMCPProcessCount) 进程 · \(sizeText(report.activeMCPTotalMemMB))",
                                     "\(report.activeMCPProcessCount) procs · \(sizeText(report.activeMCPTotalMemMB))"),
                            mono: true
                        )
                        VGKeyValueRow(
                            label: L("NPX 缓存", "NPX cache"),
                            value: sizeText(report.npxCacheMB),
                            mono: true
                        )
                    }

                    if report.totalOrphanCount > 0 {
                        VGHairline()
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("断链孤儿 \(report.totalOrphanCount) 个 · \(sizeText(report.totalOrphanMemMB))",
                                   "\(report.totalOrphanCount) orphaned · \(sizeText(report.totalOrphanMemMB))"))
                                .font(VGTypography.microSemibold)
                                .monospacedDigit()
                                .foregroundColor(.orange)
                            ForEach(report.orphanedGroups) { g in
                                HStack {
                                    Text(g.serviceName)
                                    Spacer()
                                    Text(L("\(g.processCount) 个 · \(sizeText(g.totalMemMB))", "\(g.processCount) · \(sizeText(g.totalMemMB))"))
                                        .monospacedDigit()
                                }
                                .font(VGTypography.micro)
                                .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: 磁盘占用
    private var diskSection: some View {
        VGGroupSection(L("磁盘占用", "Disk usage"), trailing: {
            if !report.diskScanned && report.disk.isEmpty && !isDemo {
                Text(L("盘点中…", "Scanning…"))
                    .font(VGTypography.micro)
                    .foregroundColor(.secondary)
            } else {
                Text(String(format: L("工具目录 %.1f GB", "Tool dirs %.1f GB"), report.diskTotalAIGB))
                    .font(VGTypography.micro)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
        }) {
            PanelCard(spacing: 7) {
                if !report.diskScanned && report.disk.isEmpty && !isDemo {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(L("正在后台盘点工具目录…", "Scanning tool directories in background…"))
                            .font(VGTypography.micro)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                ForEach(Array(report.disk.prefix(8).enumerated()), id: \.element.id) { idx, d in
                    if idx > 0 { VGHairline() }
                    HStack(spacing: 6) {
                        Image(systemName: d.purgeable ? "clock.arrow.circlepath" : "lock")
                            .font(.system(size: 9))
                            .foregroundColor(d.purgeable ? .accentColor.opacity(0.85) : .secondary.opacity(0.55))
                            .frame(width: 14)
                        Text(d.label)
                            .font(VGTypography.captionMedium)
                            .lineLimit(1)
                        Spacer()
                        if d.purgeable, d.oldMB >= 1 {
                            Text(String(format: L("旧 %.0f MB", "%.0f MB old"), d.oldMB))
                                .font(VGTypography.microSemibold)
                                .monospacedDigit()
                                .foregroundColor(.orange)
                        }
                        Text(sizeText(d.totalMB))
                            .font(VGTypography.caption)
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(width: 54, alignment: .trailing)
                    }
                    .help(d.note)
                }

                if report.purgeableMB >= 100 {
                    VGHairline()
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(L(">\(report.logRetentionDays) 天旧日志 · \(sizeText(report.purgeableMB))",
                                   ">\(report.logRetentionDays)d logs · \(sizeText(report.purgeableMB))"))
                                .font(VGTypography.captionMedium)
                                .monospacedDigit()
                                .foregroundColor(.primary.opacity(0.9))
                                .lineLimit(1)
                            HStack(spacing: 3.5) {
                                Image(systemName: "lock").font(.system(size: 7.5)).foregroundColor(.secondary.opacity(0.7))
                                Text(L("带锁项仅统计，不自动清理", "Locked items are report-only"))
                                    .font(VGTypography.tiny)
                                    .foregroundColor(.secondary.opacity(0.8))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        VGCompactButton(
                            title: L("移入废纸篓", "Move to Trash"),
                            icon: "trash",
                            style: .warning
                        ) {
                            actions.purgeLogs(report.disk.filter { $0.purgeable && $0.oldMB >= 1 })
                        }
                    }
                    .padding(.top, 1)
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "lock").font(.system(size: 8)).foregroundColor(.secondary.opacity(0.7))
                        Text(L("带锁项仅统计，不自动清理", "Locked items are report-only"))
                            .font(VGTypography.micro)
                            .foregroundColor(.secondary.opacity(0.8))
                    }
                }
            }
        }
    }

    // MARK: 设置
    private var settingsSection: some View {
        VGGroupSection(L("设置", "Settings")) {
            PanelCard(padding: 10, spacing: 4) {
                settingRow(L("定时自动清理", "Scheduled cleanup"),
                           detail: L("每 30 分钟 / 睡醒 / 内存 ≥85%", "Every 30m, after wake, or memory ≥85%"),
                           tip: L("每 30 分钟 + 睡醒后 + 内存 ≥85% 时静默巡检并清理断链进程", "Quiet check every 30m, after wake, and when memory ≥85%"),
                           isOn: Binding(get: { autoCleanOn }, set: { autoCleanOn = $0; actions.setAutoClean($0) }))
                VGHairline()
                settingRow(L("登录时自动启动", "Launch at login"),
                           detail: L("随 macOS 登录常驻菜单栏", "Start in the menu bar at login"),
                           isOn: Binding(
                            get: { isDemo ? launchAtLoginOn : (launchAtLoginOptimistic ?? report.launchAtLoginEnabled) },
                            set: { launchAtLoginOptimistic = $0; launchAtLoginOn = $0; actions.setLaunchAtLogin($0) }
                           ))
                VGHairline()
                settingRow(L("阈值通知", "Threshold alerts"),
                           detail: L("额度 80/95% · 内存 85/93% · 磁盘 90/96%", "Quota 80/95% · RAM 85/93% · Disk 90/96%"),
                           tip: L("越线时提醒一次，避免重复打扰", "Alert once when thresholds are crossed"),
                           isOn: Binding(get: { notifyOn }, set: { notifyOn = $0; actions.setThresholdNotify($0) }))
                VGHairline()
                settingRow(L("静默时段", "Quiet hours"),
                           detail: L(String(format: "%02d:00–%02d:00 暂缓普通通知", quietStart, quietEnd),
                                     String(format: "Mute routine alerts %02d:00–%02d:00", quietStart, quietEnd)),
                           tip: L("危急告警在静默时段内仍会提醒", "Critical alerts still notify during quiet hours"),
                           isOn: Binding(get: { quietHoursOn }, set: { newVal in
                               if reduceMotion { quietHoursOn = newVal } else { withAnimation(VGMotion.disclosure) { quietHoursOn = newVal } }
                               actions.setQuietHours(newVal)
                               actions.relayout()
                           }))
                if quietHoursOn {
                    HStack(spacing: 8) {
                        hourStepper(label: L("开始", "Start"), hour: $quietStart)
                        Text("→").font(VGTypography.micro).foregroundColor(.secondary)
                        hourStepper(label: L("结束", "End"), hour: $quietEnd)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(VGPalette.neutralPillFill(scheme)))
                    .transition(.opacity)
                }
                VGHairline()
                settingRow(L("出口变化通知", "Egress change alerts"),
                           detail: L("AI 出口 IP 或国家变化时提醒", "Alert when AI egress IP or country changes"),
                           tip: L("每家 10 分钟最多提醒一次", "At most once per provider every 10 minutes"),
                           isOn: Binding(get: { exitNotifyOn }, set: { exitNotifyOn = $0; actions.setExitChangeNotify($0) }))
                VGHairline()
                settingRow(L("检查更新", "Check for updates"),
                           detail: L("每天检查 GitHub 新版本（只提示）", "Daily GitHub check (notify only)"),
                           isOn: $updateCheckOn)
                if isDemo || report.claudeInstalled {
                    VGHairline()
                    settingRow(L("Claude Code 额度连接", "Claude Code quota link"),
                               detail: L("从状态栏读取官方额度", "Read official quota from status line"),
                               tip: L("原状态栏照常显示，关闭即还原备份", "Your status line stays unchanged; off restores backup"),
                               isOn: Binding(
                                get: { isDemo || (claudeBridgeOptimistic ?? report.claudeBridgeConnected) },
                                set: { claudeBridgeOptimistic = $0; actions.setQuotaBridge("claude", $0) }
                               ))
                }
                if isDemo || report.agyInstalled {
                    VGHairline()
                    settingRow(L("Antigravity 额度连接", "Antigravity quota link"),
                               detail: L("从状态栏读取官方额度", "Read official quota from status line"),
                               tip: L("原状态栏照常显示，关闭即还原备份", "Your status line stays unchanged; off restores backup"),
                               isOn: Binding(
                                get: { isDemo || (agyBridgeOptimistic ?? report.agyBridgeConnected) },
                                set: { agyBridgeOptimistic = $0; actions.setQuotaBridge("agy", $0) }
                               ))
                }
                if isDemo || report.claudeInstalled {
                    VGHairline()
                    settingRow(L("待处理会话", "Pending sessions"),
                               detail: L("通过只观察 Hook 检测批准/输入", "Observe-only hooks for approval/input"),
                               tip: L("只记事件类型和时间，不代你批准；关掉即删除", "Records event types and times only; never answers for you; off removes them"),
                               isOn: Binding(
                                get: { isDemo || (hooksOptimistic ?? report.hooksConnected) },
                                set: { hooksOptimistic = $0; actions.setPendingHooks($0) }
                               ))
                }
                if !isDemo, !ProcessScanner.shared.codexRemoteHost.isEmpty {
                    let rHost = ProcessScanner.shared.codexRemoteHost
                    VGHairline()
                    settingRow(L("Codex 远程合并", "Codex remote merge"),
                               detail: L("从 \(rHost) 拉取（跨套餐自动隔离）", "Pull from \(rHost) (auto-isolated across plans)"),
                               tip: L("关闭后停止通过 SSH 拉取远程 Codex 额度，保留主机名配置", "Stops SSH pulls of remote Codex quota while keeping the configured host"),
                               isOn: Binding(
                                get: { codexRemoteMergeOn },
                                set: { codexRemoteMergeOn = $0; actions.setCodexRemoteMerge($0) }
                               ))
                }
            }
        }
        .onChange(of: report.launchAtLoginEnabled) { _, _ in launchAtLoginOptimistic = nil }
        .onChange(of: report.claudeBridgeConnected) { _, _ in claudeBridgeOptimistic = nil }
        .onChange(of: report.agyBridgeConnected) { _, _ in agyBridgeOptimistic = nil }
        .onChange(of: report.hooksConnected) { _, _ in hooksOptimistic = nil }
        .onChange(of: report.scannedAt) { _, _ in
            launchAtLoginOptimistic = nil
            claudeBridgeOptimistic = nil
            agyBridgeOptimistic = nil
            hooksOptimistic = nil
        }
    }

    /// 内联小时步进按钮：不使用 `.pickerStyle(.menu)`，避免 NSMenu 内嵌套 NSPopUpButton 误关主面板。
    private func hourStepper(label: String, hour: Binding<Int>) -> some View {
        HStack(spacing: 4) {
            Text(label).font(VGTypography.micro).foregroundColor(.secondary)
            Button {
                let next = (hour.wrappedValue + 23) % 24
                hour.wrappedValue = next
                actions.setQuietWindow(quietStart, quietEnd)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 7, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.primary.opacity(0.10)))
                    .contentShape(Circle())
            }
            .buttonStyle(VGPressButtonStyle(scale: 0.9))
            .accessibilityLabel(L("\(label)时间减一小时", "Decrease \(label) hour"))

            Text(String(format: "%02d:00", hour.wrappedValue))
                .font(VGTypography.microMono)
                .monospacedDigit()
                .frame(width: 34, alignment: .center)

            Button {
                let next = (hour.wrappedValue + 1) % 24
                hour.wrappedValue = next
                actions.setQuietWindow(quietStart, quietEnd)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 7, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.primary.opacity(0.10)))
                    .contentShape(Circle())
            }
            .buttonStyle(VGPressButtonStyle(scale: 0.9))
            .accessibilityLabel(L("\(label)时间加一小时", "Increase \(label) hour"))
        }
    }

    private func settingRow(_ title: String, detail: String, tip: String? = nil, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(VGTypography.captionMedium)
                Text(detail)
                    .font(VGTypography.micro)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            VGCompactSwitch(isOn: isOn, label: title)
        }
        .padding(.vertical, 1.5)
        .help(tip ?? detail)
    }

    private var swapLine: String {
        guard let swap = report.aiMemory.swapGB else {
            return report.swapUsedGB > 0 ? "Swap \(formatSwap(report.swapUsedGB))" : "Swap —"
        }
        let base = "Swap \(formatSwap(swap))"
        guard let delta = report.aiMemory.swapDeltaGB else { return base }
        if report.aiMemory.swapTrend == .steady { return "\(base) (→)" }
        let mag = abs(delta) >= 1.0 ? String(format: "%.2f GB", abs(delta)) : String(format: "%.0f MB", abs(delta) * 1024)
        return "\(base) (\(report.aiMemory.swapTrend.symbol) \(mag))"
    }

    private func formatSwap(_ gb: Double) -> String {
        gb >= 1.0 ? String(format: "%.2f GB", gb) : "\(Int((gb * 1024).rounded())) MB"
    }

    private func pressureColor(_ p: AIMemoryPressure) -> Color {
        switch p {
        case .unknown: return .secondary
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private func sizeText(_ mb: Double) -> String {
        mb >= 1024 ? String(format: "%.2f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }
}
