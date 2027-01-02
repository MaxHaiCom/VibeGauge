import Cocoa
import SwiftUI
import ServiceManagement
import UserNotifications
import os

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private var timer: Timer?
    private var autoCleanTimer: Timer?
    private var isMenuOpen = false

    private var currentReport = ScanReport()
    private let reportStore = ReportStore(ScanReport())
    private weak var hostingView: NSHostingView<DashboardView>?
    private let log = Logger(subsystem: "com.haifeng.vibegauge", category: "menu")

    // UserDefaults Keys
    private let autoCleanKey = "autoCleanEnabled"
    private let quietHoursKey = "quietHoursEnabled"
    private let quietStartKey = "quietHoursStart"
    private let quietEndKey = "quietHoursEnd"

    var isAutoCleanEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: autoCleanKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: autoCleanKey)
            setupAutoCleanTimer()
        }
    }

    var isQuietHoursEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: quietHoursKey) }
        set { UserDefaults.standard.set(newValue, forKey: quietHoursKey) }
    }
    var quietHoursStart: Int {
        get { max(0, min(23, UserDefaults.standard.object(forKey: quietStartKey) as? Int ?? 23)) }
        set { UserDefaults.standard.set(max(0, min(23, newValue)), forKey: quietStartKey) }
    }
    var quietHoursEnd: Int {
        get { max(0, min(23, UserDefaults.standard.object(forKey: quietEndKey) as? Int ?? 8)) }
        set { UserDefaults.standard.set(max(0, min(23, newValue)), forKey: quietEndKey) }
    }

    /// 判断 `hour` (0...23) 是否落在 `[start, end)` 静默时段内（支持跨午夜，如 23→8）。
    static func isQuietHour(hour: Int, start: Int, end: Int) -> Bool {
        let h = ((hour % 24) + 24) % 24
        let s = ((start % 24) + 24) % 24
        let e = ((end % 24) + 24) % 24
        if s == e { return false }
        return s < e ? (h >= s && h < e) : (h >= s || h < e)
    }

    private func isCurrentlyQuiet() -> Bool {
        guard isQuietHoursEnabled else { return false }
        let hour = Calendar.current.component(.hour, from: Date())
        return Self.isQuietHour(hour: hour, start: quietHoursStart, end: quietHoursEnd)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        loadNotifyState()
        DashboardView.migrateTabSelection()
        NetworkScanner.shared.start()
        UsageHistory.shared.start()
        ProcessScanner.shared.onDiskUpdated = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.isMenuOpen else { return }
                self.updateStatus(forceFull: true)
            }
        }
        ProcessScanner.shared.onOrcaUpdated = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.isMenuOpen else { return }
                self.updateStatus(forceFull: true)
            }
        }
        ProcessScanner.shared.prefetchDiskIfNeeded()
        DispatchQueue.global(qos: .utility).async { ProxyManager.shared.syncIfInstalled(); StatuslineBridge.shared.syncIfConnected() }   // 包里脚本更新了就热替换
        updateStatus()

        timer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: true) { [weak self] _ in
            self?.updateStatus()
        }
        // 菜单打开期间 RunLoop 处于 eventTracking 模式，default 模式的定时器会停：面板开着就不刷新了
        if let timer { RunLoop.main.add(timer, forMode: .common) }

        setupAutoCleanTimer()
        setupWakeObserver()
    }

    /// 睡醒后 MCP 的父进程常常已经没了，这时候是收割的最好时机。
    /// 延迟 60 秒再跑：让系统先把网络/磁盘缓过来，也给 CLI 自己重连的机会。
    private func setupWakeObserver() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self, self.isAutoCleanEnabled else { return }
            self.log.notice("检测到系统唤醒，60 秒后巡检")
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                self?.performSilentAutoClean(reason: "唤醒")
            }
        }
    }

    private func setupAutoCleanTimer() {
        autoCleanTimer?.invalidate()
        autoCleanTimer = nil

        if isAutoCleanEnabled {
            autoCleanTimer = Timer.scheduledTimer(withTimeInterval: 1800.0, repeats: true) { [weak self] _ in
                self?.performSilentAutoClean(reason: "定时")
            }
        }
    }

    /// 触发静默清理的三个时机：定时 30 分钟、睡醒、内存吃紧。
    /// 三者共用同一条保守路径（只动连续两次扫描都是孤儿、且已孤儿 ≥120s 的），并加 5 分钟总闸防风暴。
    private var lastAutoCleanAt: TimeInterval = 0

    /// 内存吃紧该不该立刻收割（纯判断，可自测）
    public static func shouldReapForMemory(usedPct: Int, lastCleanAt: TimeInterval, now: TimeInterval) -> Bool {
        usedPct >= 85 && now - lastCleanAt >= 300
    }

    private func performSilentAutoClean(reason: String = "定时") {
        // 三条触发路径都经过这里：唤醒后排队 60 秒的那次，期间用户可能已经把开关关了
        guard isAutoCleanEnabled else { return }
        let now = Date().timeIntervalSince1970
        guard now - lastAutoCleanAt >= 300 else {
            log.debug("自动清理跳过（\(reason)）：距上次不足 5 分钟")
            return
        }
        lastAutoCleanAt = now
        log.notice("自动清理触发：\(reason)")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let report = ProcessScanner.shared.scan(mode: .background)
            // 静默清理更保守：只动「连续两次扫描都是孤儿」的，避开 CLI 正在重启 MCP 的瞬态
            let stable = ProcessScanner.shared.stableOrphans(report.orphans, minSeconds: 120)
            // 扫描要几秒，发信号前再确认一次开关
            if !stable.isEmpty, UserDefaults.standard.bool(forKey: "autoCleanEnabled") {
                // 进入清理后还要等锁、查端口：发信号前再确认一次开关没被关掉
                let r = ProcessScanner.shared.killProcesses(stable, requireStartTime: true, shouldProceed: { UserDefaults.standard.bool(forKey: "autoCleanEnabled") })
                DispatchQueue.main.async {
                    if r.killed > 0 {
                        self?.sendNotification(
                            title: L("VibeGauge 内存优化", "VibeGauge memory optimization"),
                            body: L("已静默清理 \(r.killed) 个断链 AI 进程，回收 \(String(format: "%.0f", r.freedMB)) MB 内存。", "Quietly reaped \(r.killed) orphaned AI processes, freeing \(String(format: "%.0f", r.freedMB)) MB.") + (r.skipped > 0 ? L("（\(r.skipped) 个已自行退出，跳过）", " (\(r.skipped) already exited; skipped)") : "")
                        )
                    }
                    self?.updateStatus()
                }
            }
        }
    }

    private func sendNotification(title: String, body: String, critical: Bool = false) {
        if !critical, isCurrentlyQuiet() {
            log.debug("静默时段跳过普通通知：\(title)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - 菜单生命周期 & 动静分层调度
    // 横滑切 Tab 已统一收口在 SwipeScrollView（单一通道、AppKit 自然滚动一致、带 armed 锁、详情页禁用），
    // 不再在 AppDelegate 挂双路 local scroll monitor。
    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        NetworkScanner.shared.setPanelVisible(true)
        UsageHistory.shared.setPanelVisible(true)
        reportStore.network = NetworkScanner.shared.snapshot()
        reportStore.history = UsageHistory.shared.snapshot()
        panelSyncTimer?.invalidate()
        let syncTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self, self.isMenuOpen else { return }
            let net = NetworkScanner.shared.snapshot()
            if net != self.reportStore.network { self.reportStore.network = net }
            let hist = UsageHistory.shared.snapshot()
            if hist != self.reportStore.history { self.reportStore.history = hist }
        }
        RunLoop.main.add(syncTimer, forMode: .common)
        panelSyncTimer = syncTimer
        updateStatus(forceFull: true)
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        panelSyncTimer?.invalidate()
        panelSyncTimer = nil
        NetworkScanner.shared.setPanelVisible(false)
        UsageHistory.shared.setPanelVisible(false)
        hostingView = nil
        menu.removeAllItems()
    }

    private var isScanning = false
    private var pendingFullScan = false
    private var panelSyncTimer: Timer?

    @objc func updateStatus() {
        updateStatus(forceFull: false)
    }

    func updateStatus(forceFull: Bool) {
        checkForUpdate()                    // 每天一次，没到期直接返回
        guard !isScanning else {
            if forceFull { pendingFullScan = true }
            return
        }
        isScanning = true
        reportStore.isScanning = true
        let mode: ProcessScanner.ScanMode = (isMenuOpen || forceFull || currentReport.totalMemoryGB == 0) ? .full : .background
        let keepAutoClean = isAutoCleanEnabled
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = ProcessScanner.shared.scan(mode: mode)
            DispatchQueue.main.async {
                guard let self else { return }
                var merged = report
                merged.launchAtLoginEnabled = self.isLaunchAtLoginEnabled()
                if mode == .background, self.currentReport.scannedAt > 0 {
                    let prev = self.currentReport
                    merged.disk = prev.disk
                    merged.diskTotalAIGB = prev.diskTotalAIGB
                    merged.diskScanned = prev.diskScanned
                    merged.npxCacheMB = prev.npxCacheMB
                    merged.tokens = prev.tokens
                    merged.cliUsage = prev.cliUsage
                    merged.sessions = prev.sessions
                    merged.aiMemory = prev.aiMemory
                    merged.registeredUsageKeys = prev.registeredUsageKeys
                    merged.officialCLIStates = prev.officialCLIStates
                    merged.officialCLIBinaries = prev.officialCLIBinaries
                    merged.api.coverage = prev.api.coverage
                    if !keepAutoClean {
                        merged.activeMCPProcessCount = prev.activeMCPProcessCount
                        merged.activeMCPTotalMemMB = prev.activeMCPTotalMemMB
                        merged.orphans = prev.orphans
                        merged.orphanedGroups = prev.orphanedGroups
                        merged.allOrphanPids = prev.allOrphanPids
                        merged.totalOrphanCount = prev.totalOrphanCount
                        merged.totalOrphanMemMB = prev.totalOrphanMemMB
                        merged.protected = prev.protected
                    }
                }
                self.isScanning = false
                self.reportStore.isScanning = false
                self.currentReport = merged
                if self.isMenuOpen {
                    self.reportStore.report = merged
                    let net = NetworkScanner.shared.snapshot()
                    if net != self.reportStore.network { self.reportStore.network = net }
                    let hist = UsageHistory.shared.snapshot()
                    if hist != self.reportStore.history { self.reportStore.history = hist }
                }
                self.renderStatusButton(report: merged)
                self.reapIfMemoryTight(merged)
                if self.pendingFullScan {
                    self.pendingFullScan = false
                    self.updateStatus(forceFull: true)
                }
            }
        }
    }

    /// 内存已用 ≥85% 且开了自动清理 → 不等 30 分钟，立刻走一次保守巡检
    private func reapIfMemoryTight(_ report: ScanReport) {
        guard isAutoCleanEnabled, report.totalMemoryGB > 0, report.memoryFreeValid else { return }
        let usedPct = max(0, 100 - report.freePercentage)
        guard Self.shouldReapForMemory(usedPct: usedPct, lastCleanAt: lastAutoCleanAt,
                                       now: Date().timeIntervalSince1970) else { return }
        performSilentAutoClean(reason: "内存 \(usedPct)%")
    }

    // MARK: - 芯片框架图标 (内嵌居中数字；采集失败或未就绪时画 "—")
    private func renderChipFrameImage(percentage: Int?) -> NSImage {
        let width: CGFloat = 25.0
        let height: CGFloat = 22.0

        let img = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            let bodyWidth: CGFloat = 19.5
            let bodyHeight: CGFloat = 13.0
            let bodyX: CGFloat = (width - bodyWidth) / 2.0
            let bodyY: CGFloat = (height - bodyHeight) / 2.0

            // 1. 芯片主体轮廓
            let bodyRect = NSRect(x: bodyX, y: bodyY, width: bodyWidth, height: bodyHeight)
            let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 2.8, yRadius: 2.8)
            bodyPath.lineWidth = 1.2
            NSColor.black.setStroke()
            bodyPath.stroke()

            // 2. 芯片四周引脚 (上下各 3 个金属引脚)
            let pinW: CGFloat = 1.5
            let pinH: CGFloat = 1.8
            let pinSpacing: CGFloat = 4.3
            let startX: CGFloat = bodyX + 3.4
            for i in 0..<3 {
                let px = startX + CGFloat(i) * pinSpacing
                NSBezierPath(roundedRect: NSRect(x: px, y: bodyY + bodyHeight, width: pinW, height: pinH), xRadius: 0.5, yRadius: 0.5).fill()
                NSBezierPath(roundedRect: NSRect(x: px, y: bodyY - pinH, width: pinW, height: pinH), xRadius: 0.5, yRadius: 0.5).fill()
            }

            // 3. 内部进度轻量填充
            if let pct = percentage {
                let pad: CGFloat = 1.6
                let maxW = bodyWidth - (pad * 2)
                let fillW = maxW * CGFloat(max(0, min(100, pct))) / 100.0
                if fillW > 1.0 {
                    let fillRect = NSRect(x: bodyX + pad, y: bodyY + pad, width: fillW, height: bodyHeight - (pad * 2))
                    let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 1.6, yRadius: 1.6)
                    NSColor.black.withAlphaComponent(0.22).setFill()
                    fillPath.fill()
                }
            }

            // 4. 居中数字或占位符
            let text = percentage.map { "\($0)" } ?? "—"
            let fontSize: CGFloat = ((percentage ?? 0) >= 100) ? 7.2 : 8.5
            let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold)
            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = .center
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.black,
                .paragraphStyle: pStyle
            ]
            let textSize = (text as NSString).size(withAttributes: attrs)
            let textY = bodyY + (bodyHeight - textSize.height) / 2.0
            let textRect = NSRect(x: bodyX, y: textY, width: bodyWidth, height: textSize.height)
            text.draw(in: textRect, withAttributes: attrs)
            return true
        }

        img.isTemplate = true
        return img
    }

    /// 图标仍然只画内存可用 %（不掺额度，免得菜单栏变成花的）。
    /// 压力信号只走两条出口：越线弹通知 + 悬停 tooltip 里列全部。
    private func renderStatusButton(report: ScanReport) {
        evaluateExitChanges()
        guard let button = statusItem.button else { return }
        let memValid = report.totalMemoryGB > 0 && report.memoryFreeValid
        button.image = renderChipFrameImage(percentage: memValid ? report.freePercentage : nil)
        button.imagePosition = .imageOnly
        button.title = ""
        button.attributedTitle = NSAttributedString(string: "")

        let signals = report.pressures
        let header = memValid
            ? L("VibeGauge · 内存可用 \(report.freePercentage)%", "VibeGauge · \(report.freePercentage)% memory free")
            : L("VibeGauge · 内存暂不可用", "VibeGauge · memory unavailable")
        button.toolTip = ([header, L("—— 以下为已用 %（越高越紧）——", "— below: % used (higher is tighter) —")]
                          + signals.prefix(8).map { "\($0.short)  \($0.pct)%" + ($0.level > 0 ? "  ⚠︎" : "") }).joined(separator: "\n")
        evaluateThresholds(signals)
        evaluateForecasts(report)
        evaluatePending(report)
    }

    // MARK: - 预计打满提醒（每池每周期一次；预测要持续 15 分钟才算稳定；重启不重报）

    private var forecastFirstSeen: [String: TimeInterval] = [:]
    private let forecastNotifiedKey = "vg.forecastNotified"
    static let forecastStableAfter: TimeInterval = 15 * 60

    /// 返回这一轮该发的键：持续预测够久、且这个周期没报过
    static func dueForecasts(_ candidates: [ForecastCandidate], firstSeen: inout [String: TimeInterval],
                             notified: Set<String>, now: TimeInterval) -> [ForecastCandidate] {
        let live = Set(candidates.map(\.key))
        firstSeen = firstSeen.filter { live.contains($0.key) }       // 预测消失 → 重新计时
        var due: [ForecastCandidate] = []
        for c in candidates where !notified.contains(c.key) {
            let since = firstSeen[c.key] ?? now
            firstSeen[c.key] = since
            if now - since >= forecastStableAfter { due.append(c) }
        }
        return due
    }

    private var forecastLastEval: TimeInterval = 0

    private func evaluateForecasts(_ report: ScanReport) {
        let now = Date().timeIntervalSince1970
        // 「持续 15 分钟」只算真的在看着的时间：通知关着、或两次扫描隔太久（睡眠）都重新计时
        if !isThresholdNotifyEnabled || now - forecastLastEval > 120 { forecastFirstSeen = [:] }
        forecastLastEval = now
        // 键里带重置点：重置点一周前的旧周期键留着没用（每轮都清，不只在有新通知时）
        var notified = Set(UserDefaults.standard.stringArray(forKey: forecastNotifiedKey) ?? [])
            .filter { Double($0.split(separator: "@").last ?? "").map { $0 > now - 8 * 86400 } ?? false }
        guard isThresholdNotifyEnabled else { return }
        let history = UsageHistory.shared.snapshot()
        var windows: [(id: String, platform: String, pool: String, window: QuotaWindow?, profile: ActivityProfile?)] = []
        for l in report.detectedLLMs {
            let profile = history.activityProfile(for: l.name)
            let sec = l.secondaryPoolName.isEmpty ? L("副池", "secondary") : l.secondaryPoolName
            windows += [("\(l.id)|5h", l.name, "5h", l.fiveHour, profile), ("\(l.id)|weekly", l.name, L("周", "weekly"), l.sevenDay, profile),
                        ("\(l.id)|monthly", l.name, L("月", "monthly"), l.monthly, profile),
                        ("\(l.id)|sec5h", l.name, "\(sec) 5h", l.secondaryFiveHour, profile),
                        ("\(l.id)|secweekly", l.name, "\(sec) \(L("周", "weekly"))", l.secondarySevenDay, profile)]
        }
        for p in report.api.providers {
            windows += [("\(p.id)|5h", p.displayName, "5h", p.fiveHour, nil),
                        ("\(p.id)|weekly", p.displayName, L("周", "weekly"), p.sevenDay, nil),
                        ("\(p.id)|monthly", p.displayName, L("月", "monthly"), p.monthly, nil)]
        }
        let due = Self.dueForecasts(ForecastCandidate.find(in: windows, now: now), firstSeen: &forecastFirstSeen, notified: notified, now: now)
        for c in due {
            sendNotification(title: c.title, body: c.body)
            notified.insert(c.key)
        }
        UserDefaults.standard.set(notified.sorted(), forKey: forecastNotifiedKey)
    }

    // MARK: - 阈值通知
    // 每次扫描（8s）都评一遍，靠"同键同级只报一次"去重；掉回警告线下 5 点才解除，避免在阈值上来回抖。
    // 状态落 UserDefaults：不然每次重启 App 都把"本来就满"的池子重报一遍（实测很吵）
    private var notifiedLevel: [String: Int] = [:]
    private var notifiedAt: [String: TimeInterval] = [:]
    private var didSeedNotifyState = false
    private let notifyKey = "thresholdNotifyEnabled"

    var isThresholdNotifyEnabled: Bool {
        get { UserDefaults.standard.object(forKey: notifyKey) == nil ? true : UserDefaults.standard.bool(forKey: notifyKey) }
        set { UserDefaults.standard.set(newValue, forKey: notifyKey) }
    }

    var isExitChangeNotifyEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "exitChangeNotifyEnabled") == nil ? true : UserDefaults.standard.bool(forKey: "exitChangeNotifyEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "exitChangeNotifyEnabled") }
    }

    static func shouldNotifyExit(lastAt: TimeInterval?, now: TimeInterval) -> Bool {
        lastAt.map { now - $0 >= 600 } ?? true
    }

    private func evaluateExitChanges() {
        let events = NetworkScanner.shared.drainExitEvents()
        guard isExitChangeNotifyEnabled else { return }  // 关闭期间的变化不在重新打开时补报
        let defaults = UserDefaults.standard
        for event in events {
            let key = "vg.exitNotifiedAt.\(event.aiName)"
            let now = Date().timeIntervalSince1970
            let last = defaults.object(forKey: key) as? Double
            guard Self.shouldNotifyExit(lastAt: last, now: now) else { continue }
            defaults.set(now, forKey: key)
            sendNotification(title: (event.isCountryChange ? "⛔️ " : "⚠️ ") + L("\(event.aiName) 出口变化（本 App 探测）", "\(event.aiName) egress changed (as probed by this app)"),
                             body: L("\(event.oldIP)（\(event.oldLoc)）→ \(event.newIP)（\(event.newLoc)）", "\(event.oldIP) (\(event.oldLoc)) → \(event.newIP) (\(event.newLoc))"))
        }
    }

    private func evaluateThresholds(_ signals: [PressureSignal]) {
        let live = Set(signals.map { $0.key })
        notifiedLevel = notifiedLevel.filter { live.contains($0.key) }   // 额度换窗口 → 键变了 → 旧状态丢掉
        notifiedAt = notifiedAt.filter { live.contains($0.key) }

        // 启动后第一轮只建基线，不报：本来就满的池子（如 Gemini 三方）不该在每次开机/重启时再吼一遍。
        // 之后只有"运行期间真的越线"才提醒。
        if !didSeedNotifyState {
            didSeedNotifyState = true
            let seeded = signals.filter { notifiedLevel[$0.key] == nil }
            for s in seeded { notifiedLevel[s.key] = s.level }
            persistNotifyState()
            log.notice("阈值通知：启动基线 \(signals.count) 条信号，新建 \(seeded.count) 条，本轮不报")
            return
        }

        guard isThresholdNotifyEnabled else { return }
        let now = Date().timeIntervalSince1970
        var dirty = false

        for s in signals {
            let last = notifiedLevel[s.key] ?? 0
            if s.level > last {
                guard Self.shouldNotify(level: s.level, lastLevel: last, lastAt: notifiedAt[s.key] ?? 0, now: now) else { continue }
                notifiedLevel[s.key] = s.level
                notifiedAt[s.key] = now
                dirty = true
                sendNotification(
                    title: (s.level >= 2 ? "⛔️ " : "⚠️ ") + "\(s.short) \(s.pct)%",
                    body: s.detail,
                    critical: s.level >= 2
                )
            } else if s.level == 0, last > 0, s.pct < s.warn - 5 {
                notifiedLevel[s.key] = 0
                dirty = true
            }
        }
        if dirty { persistNotifyState() }
    }

    private static let notifyCooldown: TimeInterval = 4 * 3600

    /// 冷却只防「在警告线上抖来抖去」：从 0 重新升到警告，4 小时内只报一次；
    /// 危急（不管是从警告升上来，还是回落后直接冲上去）立刻报，不受冷却限制
    static func shouldNotify(level: Int, lastLevel: Int, lastAt: TimeInterval, now: TimeInterval) -> Bool {
        guard level > lastLevel else { return false }
        return lastLevel > 0 || level >= 2 || now - lastAt >= notifyCooldown
    }
    private let notifyStateKey = "vg.notifyState"       // [key: "level|lastAt"]

    private func loadNotifyState() {
        guard let raw = UserDefaults.standard.dictionary(forKey: notifyStateKey) as? [String: String] else { return }
        for (k, v) in raw {
            let parts = v.split(separator: "|")
            guard parts.count == 2, let lv = Int(parts[0]), let at = Double(parts[1]) else { continue }
            notifiedLevel[k] = lv
            notifiedAt[k] = at
        }
    }

    private func persistNotifyState() {
        var raw: [String: String] = [:]
        for (k, lv) in notifiedLevel { raw[k] = "\(lv)|\(notifiedAt[k] ?? 0)" }
        UserDefaults.standard.set(raw, forKey: notifyStateKey)
    }

    // MARK: - NSMenuDelegate (嵌入 SwiftUI 面板)
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // 菜单弹出直接用最新缓存快照，主线程不做任何扫描；之后跟着 reportStore 刷新
        reportStore.report = currentReport
        reportStore.network = NetworkScanner.shared.snapshot()
        reportStore.history = UsageHistory.shared.snapshot()

        // 面板（Tab 切换，高度随当前 Tab 内容自适应，超过屏幕才滚动）。所有动作都在面板里，菜单只留退出。
        var actions = PanelActions()
        actions.cleanOrphans = { [weak self] shown in
            self?.menu.cancelTracking()
            self?.cleanOrphans(shown)
        }
        actions.cleanNPX = { [weak self] in
            self?.menu.cancelTracking()
            self?.cleanNPXAction()
        }
        actions.rescan = { [weak self] in self?.updateStatus(forceFull: true) }
        actions.refreshStats = { [weak self] in
            UsageHistory.shared.refreshNow()
            if let self { self.reportStore.history = UsageHistory.shared.snapshot() }
        }
        actions.retestNetwork = { [weak self] in
            NetworkScanner.shared.forceRefresh()
            if let self { self.reportStore.network = NetworkScanner.shared.snapshot() }
        }
        actions.setAutoClean = { [weak self] on in self?.isAutoCleanEnabled = on }
        actions.setLaunchAtLogin = { [weak self] on in self?.setLaunchAtLogin(on) }
        actions.setThresholdNotify = { [weak self] on in self?.isThresholdNotifyEnabled = on }
        actions.setExitChangeNotify = { [weak self] on in self?.isExitChangeNotifyEnabled = on }
        actions.setQuietHours = { [weak self] on in self?.isQuietHoursEnabled = on }
        actions.setQuietWindow = { [weak self] start, end in
            self?.quietHoursStart = start
            self?.quietHoursEnd = end
        }
        actions.installProxy = { [weak self] in
            self?.menu.cancelTracking()
            self?.installProxy()
        }
        actions.uninstallProxy = { [weak self] in
            self?.menu.cancelTracking()
            self?.uninstallProxy()
        }
        actions.copyProxyPrefix = { [weak self] in self?.copyProxyPrefix() }
        actions.purgeLogs = { [weak self] shown in
            self?.menu.cancelTracking()
            self?.purgeLogs(shown)
        }
        actions.relayout = { [weak self] in self?.relayoutMenuPanel() }
        actions.quit = { NSApp.terminate(nil) }
        actions.setQuotaBridge = { [weak self] tool, on in self?.setQuotaBridge(tool, on: on) }
        actions.setPendingHooks = { [weak self] on in self?.setPendingHooks(on) }
        actions.setCodexRemoteMerge = { [weak self] on in
            UserDefaults.standard.set(!on, forKey: "codexRemoteMergeDisabled")
            self?.updateStatus(forceFull: true)
        }
        actions.addUsageKey = { [weak self] in
            self?.menu.cancelTracking()
            DispatchQueue.main.async { self?.addUsageKey() }
        }
        actions.removeUsageKey = { [weak self] account in
            if !OfficialQuota.shared.remove(account) {
                self?.sendNotification(title: L("没有删掉", "Not removed"), body: L("钥匙串拒绝删除这条 key，可在「钥匙串访问」里搜 com.haifeng.vibegauge.usage-key 手动删除",
                                                                                   "Keychain refused to delete the key; search com.haifeng.vibegauge.usage-key in Keychain Access to remove it"))
            }
            self?.updateStatus(forceFull: true)
        }
        actions.connectCLI = { [weak self] c in
            self?.menu.cancelTracking()
            OfficialQuota.shared.openConnect(c)
        }

        let dashboard = DashboardView(
            store: reportStore,
            settings: PanelSettings(autoClean: isAutoCleanEnabled,
                                    launchAtLogin: isLaunchAtLoginEnabled(),
                                    thresholdNotify: isThresholdNotifyEnabled,
                                    exitChangeNotify: isExitChangeNotifyEnabled,
                                    quietHours: isQuietHoursEnabled,
                                    quietStart: quietHoursStart,
                                    quietEnd: quietHoursEnd),
            actions: actions
        )

        let hosting = NSHostingView(rootView: dashboard)
        hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        hostingView = hosting

        let cardItem = NSMenuItem()
        cardItem.view = hosting
        menu.addItem(cardItem)

        // 退出按钮在面板底栏（右边是语言切换）；这里留一个隐藏项，只为 ⌘Q 照常可用
        let quitItem = NSMenuItem(title: L("退出 VibeGauge", "Quit VibeGauge"), action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        quitItem.isHidden = true
        quitItem.allowsKeyEquivalentWhenHidden = true
        menu.addItem(quitItem)
    }

    /// 内容高度变了（切 Tab / 数据到达 / 卡片增减）→ 按新 fittingSize 改 frame。
    /// 实测 macOS 14：NSMenu 打开后会跟着自定义视图的 frame 实时重排（菜单窗口高度随之变），不需要关掉重开。
    private func relayoutMenuPanel() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let h = self.hostingView else { return }
            let size = h.fittingSize
            guard abs(size.height - h.frame.height) > 1 else { return }
            let before = h.window?.frame.height ?? -1
            h.frame.size = size
            self.log.debug("relayout fitting=\(Int(size.height)) menuWindow before=\(Int(before))")
        }
    }

    // MARK: - Actions
    // kill 里有 300ms 等待，rm -rf 走盘：都不在主线程做
    @objc func cleanOrphansAction() { cleanOrphans(currentReport.orphans) }

    /// targets = 用户在面板上看到的那一份；killProcesses 发信号前还会逐个复核 pid 与命令行
    private func cleanOrphans(_ targets: [OrphanProc]) {
        guard !targets.isEmpty else { return }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = ProcessScanner.shared.killProcesses(targets)
            DispatchQueue.main.async {
                self?.sendNotification(
                    title: L("清理完成", "Cleanup complete"),
                    body: L("已释放 \(r.killed) 个断链 AI 进程，回收 \(String(format: "%.0f", r.freedMB)) MB 内存。", "Freed \(String(format: "%.0f", r.freedMB)) MB by reaping \(r.killed) orphaned AI processes.") + (r.skipped > 0 ? L("（\(r.skipped) 个已自行退出或 pid 变化，已跳过）", " (\(r.skipped) already exited or changed pid; skipped)") : "")
                )
                self?.updateStatus()
            }
        }
    }

    /// 删文件是不可逆动作 → 先弹确认，把"删什么、删多少、会失去什么、能不能捞回来"全写清楚
    @objc func purgeLogsAction() { purgeLogs(currentReport.disk.filter { $0.purgeable && $0.oldMB >= 1 }) }

    private func purgeLogs(_ items: [DiskItem]) {
        let days = ProcessScanner.shared.logRetentionDays
        let totalMB = items.reduce(0.0) { $0 + $1.oldMB }
        let totalFiles = items.reduce(0) { $0 + $1.oldFiles }
        guard totalFiles > 0 else { return }

        let alert = NSAlert()
        alert.messageText = L("清理 \(days) 天前的会话记录？", "Clean session records older than \(days) days?")
        alert.informativeText = items.map {
            String(format: L("· %@：%d 个文件 %.0f MB\n  %@", "· %@: %d files %.0f MB\n  %@"), $0.label, $0.oldFiles, $0.oldMB, $0.note)
        }.joined(separator: "\n")
        + String(format: L("\n\n合计 %d 个文件 %.2f GB，移入废纸篓（可恢复）。\n近 %d 天的一个都不动。", "\n\nTotal: %d files, %.2f GB, moved to Trash (recoverable).\nFiles newer than %d days are untouched."),
                 totalFiles, totalMB / 1024, days)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("移入废纸篓", "Move to Trash"))
        alert.addButton(withTitle: L("取消", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = ProcessScanner.shared.purgeOldSessionLogs(olderThanDays: days)
            DispatchQueue.main.async {
                self?.sendNotification(
                    title: L("会话记录已清理", "Session records cleaned"),
                    body: String(format: L("%d 个文件、%.2f GB 已移入废纸篓。", "%d files, %.2f GB moved to Trash."), r.files, r.freedMB / 1024)
                        + (r.failed > 0 ? L("（\(r.failed) 个失败，多半是权限）", " (\(r.failed) failed, likely permissions)") : "")
                )
                self?.updateStatus()
            }
        }
    }

    @objc func cleanNPXAction() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let freedMB = ProcessScanner.shared.cleanNPXCache()
            DispatchQueue.main.async {
                self?.sendNotification(
                    title: L("NPX 缓存已清理", "NPX cache cleaned"),
                    body: L("已清空 ~/.npm/_npx 目录，释放约 \(String(format: "%.1f", freedMB)) MB 磁盘空间。", "Cleared ~/.npm/_npx and freed about \(String(format: "%.1f", freedMB)) MB of disk space.")
                )
                self?.updateStatus()
            }
        }
    }

    func installProxy() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var msg = L("已安装并启动，前缀 \(ProxyManager.shared.prefix)，登录自启。", "Installed and started; prefix \(ProxyManager.shared.prefix); starts at login.")
            do { try ProxyManager.shared.install() } catch { msg = L("安装失败：\(error.localizedDescription)", "Installation failed: \(error.localizedDescription)") }
            DispatchQueue.main.async {
                self?.sendNotification(title: L("API 记账代理", "API accounting proxy"), body: msg)
                self?.updateStatus()
            }
        }
    }

    func checkForUpdate() {
        UpdateChecker.shared.checkIfDue { [weak self] v in
            self?.sendNotification(title: L("VibeGauge 有新版本 v\(v)", "VibeGauge v\(v) is available"),
                                   body: L("点面板底部的「新版本」打开下载页。", "Click “Update” at the bottom of the panel to open the download page."))
        }
    }

    /// 登记一个查额度用的 API key：选厂商 + 粘贴 key → 存钥匙串（不落任何文件），随后后台查一次
    func addUsageKey() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("添加 API key 查额度", "Add an API key for quota")
        alert.informativeText = L("key 只存进本机钥匙串，只发给该厂商自己的用量 / 余额接口，每 5 分钟查一次；不经过记账代理也能看到。",
                                  "The key is stored only in your Keychain and sent only to that provider's own usage / balance endpoint, every 5 minutes. Works without the proxy.")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 32, width: 300, height: 26), pullsDown: false)
        popup.addItems(withTitles: OfficialQuota.providers.map { "\($0.name) · \($0.host)" })
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "API key"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 60))
        box.addSubview(popup)
        box.addSubview(field)
        alert.accessoryView = box
        alert.addButton(withTitle: L("保存", "Save"))
        alert.addButton(withTitle: L("取消", "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let p = OfficialQuota.providers[max(0, popup.indexOfSelectedItem)]
        do {
            try OfficialQuota.shared.register(host: p.host, key: field.stringValue)
            sendNotification(title: L("已保存到钥匙串", "Saved to Keychain"),
                             body: L("\(p.name) 的额度会在一分钟内出现在「API」或「订阅」页。", "\(p.name) usage shows up on the API or Plans tab within a minute."))
        } catch {
            sendNotification(title: L("没有保存", "Not saved"), body: error.localizedDescription)
        }
        updateStatus()
    }

    /// 连接 / 断开状态栏桥接（改的是 Claude Code / agy 的 settings.json，脚本会先备份）
    /// 待处理会话：往 Claude Code 的 hooks 里写（或删）本脚本的观察型 Hook
    func setPendingHooks(_ on: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var title = on ? L("待处理会话已开启", "Pending sessions on") : L("待处理会话已关闭", "Pending sessions off")
            var body = on
                ? L("新开的 Claude Code 会话生效。只记事件类型和时间，不代你批准；原配置已备份为 settings.json.vibegauge-hooks-backup。",
                    "Takes effect in new Claude Code sessions. Only event types and times are recorded; it never answers for you. Settings backed up to settings.json.vibegauge-hooks-backup.")
                : L("已从 Claude Code 配置里删掉 VibeGauge 的 Hook，其他 Hook 不动。", "VibeGauge's hooks were removed from Claude Code settings; other hooks are untouched.")
            var failed = false
            do {
                if on { try StatuslineBridge.shared.connectHooks() } else { try StatuslineBridge.shared.disconnectHooks() }
            } catch {
                failed = true
                title = on ? L("开启失败", "Couldn't turn on") : L("关闭失败", "Couldn't turn off")
                body = error.localizedDescription
            }
            DispatchQueue.main.async {
                self?.sendNotification(title: title, body: body, critical: failed)
                self?.updateStatus(forceFull: true)
            }
        }
    }

    // MARK: - 等你处理的会话提醒：等批准超过 1 分钟，每次等待只提醒一次
    static let pendingNotifyAfter: TimeInterval = 60

    /// 已提醒过的等待（会话@起点 → 提醒时刻）存盘：重启、一次读不到文件都不会重报；24 小时后自然清掉
    private func evaluatePending(_ report: ScanReport) {
        let now = Date().timeIntervalSince1970
        let key = "vg.pendingNotified"
        var notified = (UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:]).filter { now - $0.value < 86400 }
        for p in report.pending where p.kind == .permission && now - p.since >= Self.pendingNotifyAfter {
            let id = "\(p.id)@\(Int(p.since))"
            guard notified[id] == nil else { continue }
            notified[id] = now
            let dir = (p.cwd as NSString).lastPathComponent
            // 批准本身没有 Hook 事件：能确定的只有「请求过批准、还没结果」，文案不说死「在等你」
            sendNotification(title: L("⏸ 会话可能在等你批准", "⏸ A session may be waiting for approval"),
                             body: L("\(dir.isEmpty ? "Claude Code" : dir)：\(p.tool.isEmpty ? "工具调用" : p.tool) 请求批准已 \(Int((now - p.since) / 60)) 分钟，还没有结果",
                                     "\(dir.isEmpty ? "Claude Code" : dir): \(p.tool.isEmpty ? "a tool call" : p.tool) asked for approval \(Int((now - p.since) / 60)) min ago, no result yet"))
        }
        UserDefaults.standard.set(notified, forKey: key)
    }

    func setQuotaBridge(_ raw: String, on: Bool) {
        guard let tool = StatuslineBridge.Tool(rawValue: raw) else { return }
        let name = tool == .claude ? "Claude Code" : "agy"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var title = on ? L("额度已连接", "Quota connected") : L("额度连接已断开", "Quota disconnected")
            var body = on
                ? L("在 \(name) 里发一条消息，额度就会出现在面板上。原状态栏照常显示，原配置已备份为 settings.json.vibegauge-backup。",
                    "Send a message in \(name) and the quota shows up here. Your status line is unchanged; settings were backed up to settings.json.vibegauge-backup.")
                : L("\(name) 的状态栏已还原。", "\(name) status line restored.")
            var failed = false
            do {
                if on { try StatuslineBridge.shared.connect(tool) } else { try StatuslineBridge.shared.disconnect(tool) }
            } catch {
                failed = true
                title = on ? L("连接失败", "Couldn't connect") : L("断开失败", "Couldn't disconnect")
                body = error.localizedDescription
            }
            DispatchQueue.main.async {
                self?.sendNotification(title: title, body: body, critical: failed)
                self?.updateStatus(forceFull: true)
            }
        }
    }

    func uninstallProxy() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            ProxyManager.shared.uninstall()
            DispatchQueue.main.async {
                self?.sendNotification(title: L("API 记账代理", "API accounting proxy"), body: L("已停止并卸载。记账文件保留在 ~/.config/vibegauge/。", "Stopped and uninstalled. Accounting files remain in ~/.config/vibegauge/."))
                self?.updateStatus()
            }
        }
    }

    func copyProxyPrefix() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ProxyManager.shared.prefix, forType: .string)
    }

    private func setLaunchAtLogin(_ on: Bool) {
        if #available(macOS 13.0, *) {
            do {
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                log.error("切换登录启动失败: \(error.localizedDescription)")
                sendNotification(
                    title: L("登录时启动设置失败", "Couldn't update Launch at Login"),
                    body: error.localizedDescription,
                    critical: true
                )
            }
            updateStatus(forceFull: true)
        }
    }

    private func isLaunchAtLoginEnabled() -> Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    @objc func quitAction() {
        NSApplication.shared.terminate(nil)
    }
}
