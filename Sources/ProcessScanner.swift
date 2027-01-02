import Foundation
import Darwin
import os

// MARK: - 扫描器

public final class ProcessScanner {
    public enum ScanMode {
        /// 面板关闭时的低开销背景巡检：只采系统内存/磁盘、额度、待处理会话（仅开启 Hooks）与孤儿（仅开启自动清理）
        case background
        /// 面板打开 / CLI 导出 / 自测时的完整扫描
        case full
    }

    public static let shared = ProcessScanner()

    let lock = NSRecursiveLock()
    let diskLock = NSLock()
    let diskQueue = DispatchQueue(label: "com.haifeng.vibegauge.disk", qos: .utility)
    var diskInFlight = false
    var npxInFlight = false
    public var onDiskUpdated: (() -> Void)?
    public var onOrcaUpdated: (() -> Void)?
    private let aiTracker = AIMemoryTracker()
    let log = Logger(subsystem: "com.haifeng.vibegauge", category: "scan")
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let env = ProcessInfo.processInfo.environment

    // 缓存：JSON 文件按 mtime 缓存（上限 32 条防长期常驻字典膨胀）
    var jsonCache: [String: (mtime: TimeInterval, at: TimeInterval, json: [String: Any])] = [:]
    var grokTurnCache: [String: (mtime: TimeInterval, day: TimeInterval, turns: Int)] = [:]
    // 缓存：会话 jsonl 增量解析状态
    struct FileParseState {
        var mtime: TimeInterval = 0
        var size: UInt64 = 0
        var parsedOffset: UInt64 = 0
        var head = Data()          // 文件前 256 字节指纹，识别原地重写 / 替换
        var turns: [String: InteractionRecord] = [:]
        var anomalies: [String: (ts: TimeInterval, final: Bool, kind: RequestAnomalies.Kind)] = [:]   // uuid → 错误事件
        var compactions: [String: Compaction] = [:]     // uuid → 压缩事件（compact_boundary）
    }
    /// Codex 活跃会话的增量读取状态（上下文水位、压缩次数）
    var codexCtxStates: [String: CodexCtxState] = [:]
    /// Codex 活跃会话今日用量增量读取状态（mtime/size/inode/offset/头部指纹）
    struct CodexUsageFileState {
        var mtime: TimeInterval = 0
        var size: UInt64 = 0
        var inode: UInt64 = 0
        var offset: UInt64 = 0
        var head = Data()
        var day: TimeInterval = 0
        var base = CLIUsage(name: "Codex")
        var last: (ts: TimeInterval, usage: CLIUsage)? = nil
        var prevSnap: (Int64, Int64)? = nil
        var requests = 0
    }
    /// 最近一次 scanTokens 算出的今日请求异常（详情页用）
    var claudeAnomalies = RequestAnomalies()
    var fileStates: [String: FileParseState] = [:]
    /// 会话文件 → 工作目录。文件里写的 cwd 是权威值；目录名那种把 / 换成 - 的编码解不回来
    /// （`vibe-gauge` 会被拆成 vibe/gauge），所以一律读文件。读到就缓存，上限 256 条防无限增长。
    var fileCwdCache: [String: String] = [:]

    // 缓存：贵操作节流
    var npxCache: (mb: Double, at: TimeInterval)? = nil
    /// 本机模型服务的 HTTP 探测结果（URL → 时刻 + JSON；json 为 nil = 不可达）
    var localProbeCache: [String: (at: TimeInterval, json: Any?)] = [:]
    /// Kimi web 端口归属检查缓存（5s），避免未开 kimi web 时每轮高频遍历所有 socket fd
    var kimiPortCache: [Int: (at: TimeInterval, owned: Bool)] = [:]

    /// 由 launchd 托管的常驻服务：ppid 天然是 1，但它们是「该活着的」，绝不能当孤儿杀。
    /// 从 plist 的 Program / ProgramArguments 里取出非解释器的实参当特征（取解释器路径会保护掉所有 python/node，太宽）。
    var launchdCache: (at: TimeInterval, tokens: [(token: String, label: String)])? = nil
    let interpreters: Set<String> = ["python", "python3", "node", "bun", "deno", "ruby", "perl", "sh", "bash", "zsh", "env", "uvx", "npx", "uv", "npm", "pnpm", "yarn", "open", "osascript"]

    let whitelist = [
        "CleanMyMac", "figma-agent-bridge", "tailscale", "docker", "com.docker",
        "/System", "/usr/libexec", "/usr/sbin"
    ]

    let serviceDefinitions: [(key: String, name: String)] = [
        ("apple-docs", L("Apple Docs 接口服务", "Apple Docs service")),
        ("chrome-devtools", L("Chrome DevTools 自动化插件", "Chrome DevTools automation")),
        ("notebooklm", L("NotebookLM 交互插件", "NotebookLM integration")),
        ("xcodebuildmcp", L("Xcode 构建工具插件", "Xcode build tool")),
        ("mcpvault", L("Obsidian Vault 插件", "Obsidian Vault plugin")),
        ("magicuidesign", L("Magic UI 设计工具", "Magic UI design tool")),
        ("meigen", L("Meigen 图像服务", "Meigen image service")),
        ("context7", L("Context7 检索服务", "Context7 retrieval service"))
    ]

    // MARK: 基础工具

    /// 直接执行指定二进制（不经 `/bin/zsh`），丢弃 stderr 防管道满死锁，带超时保护。
    func execBinary(_ path: String, _ args: [String], timeout: TimeInterval = 10) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return "" }
        final class DataBox { let lock = NSLock(); var data = Data() }
        let box = DataBox()
        let readDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            let d = pipe.fileHandleForReading.readDataToEndOfFile()
            box.lock.lock(); box.data = d; box.lock.unlock()
            readDone.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + 0.3) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            try? pipe.fileHandleForReading.close()
            return ""
        }
        _ = readDone.wait(timeout: .now() + 1)
        box.lock.lock(); defer { box.lock.unlock() }
        return String(data: box.data, encoding: .utf8) ?? ""
    }

    func execute(_ cmd: String) -> String {
        execBinary("/bin/zsh", ["-c", cmd], timeout: 15)
    }

    /// 按 mtime 缓存的 JSON 读取（带条目上限防长期运行无界增长）
    func readJSON(_ path: String) -> [String: Any]? {
        let now = Date().timeIntervalSince1970
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let mod = attrs[.modificationDate] as? Date else {
            jsonCache[path] = nil
            return nil
        }
        let mtime = mod.timeIntervalSince1970
        if let c = jsonCache[path], c.mtime == mtime {
            jsonCache[path] = (mtime, now, c.json)
            return c.json
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if jsonCache.count >= 32, let oldest = jsonCache.min(by: { $0.value.at < $1.value.at })?.key {
            jsonCache[oldest] = nil
        }
        jsonCache[path] = (mtime, now, json)
        return json
    }

    /// 读文件尾部 maxBytes（整行对齐由调用方处理）
    func readTail(_ path: String, maxBytes: Int) -> String {
        guard let fh = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? fh.seek(toOffset: start)
        let data = fh.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self)
    }

    func parseISO(_ s: String?) -> TimeInterval? { Fmt.parseISODate(s) }

    func clampPct(_ n: NSNumber?) -> Int? {
        guard let n = n, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return Fmt.pct(n.doubleValue)
    }

    // MARK: 原生系统内存采集（零子进程）

    private func readMemoryStats(into report: inout ScanReport) {
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        report.totalMemoryGB = totalBytes / 1_073_741_824.0
        report.memoryFreeValid = false

        var freePct: Int? = nil
        var level: Int32 = 0
        var levelSize = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_level", &level, &levelSize, nil, 0) == 0, (0...100).contains(level) {
            freePct = Int(level)
        }

        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        var vmStat = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kerr = withUnsafeMutablePointer(to: &vmStat) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(host, HOST_VM_INFO64, intPtr, &count)
            }
        }
        var pageSize: vm_size_t = 0
        host_page_size(host, &pageSize)
        if kerr == KERN_SUCCESS, pageSize > 0 {
            report.compressorGB = Double(vmStat.compressor_page_count) * Double(pageSize) / 1_073_741_824.0
        }

        if let freePct {
            report.freePercentage = freePct
            report.memoryFreeValid = true
        } else {
            // 回退：老系统取不到 kern.memorystatus_level 时才走 memory_pressure
            let pressureOut = execBinary("/usr/bin/memory_pressure", [])
            let pageBytes = Self.memoryPressurePageSize(pressureOut) ?? Double(getpagesize())
            for line in pressureOut.components(separatedBy: "\n") {
                if line.contains("System-wide memory free percentage:"), let v = line.split(separator: ":").last,
                   let parsed = Int(v.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)),
                   (0...100).contains(parsed) {
                    report.freePercentage = parsed
                    report.memoryFreeValid = true
                } else if kerr != KERN_SUCCESS, line.contains("Pages used by compressor:"), let v = line.split(separator: ":").last {
                    report.compressorGB = (Double(v.trimmingCharacters(in: .whitespaces)) ?? 0) * pageBytes / 1_073_741_824.0
                }
            }
        }
        report.usedMemoryGB = report.memoryFreeValid ? report.totalMemoryGB * (1.0 - Double(report.freePercentage) / 100.0) : 0
    }

    func readSwapUsageGB() -> Double {
        var xsw = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &xsw, &size, nil, 0) == 0 else { return .nan }
        return Double(xsw.xsu_used) / 1_073_741_824.0
    }

    // MARK: 全量 / 背景扫描

    public func scan(refreshRemote: Bool = true, mode: ScanMode = .full, syncDisk: Bool = false, syncOrca: Bool = false) -> ScanReport {
        if refreshRemote { refreshRemoteCodexIfDue() }  // 异步刷新，不占扫描锁
        if refreshRemote || syncOrca { refreshOrcaIfDue(sync: syncOrca) }
        return autoreleasepool {
            lock.lock(); defer { lock.unlock() }
            let now = Date().timeIntervalSince1970
            var report = ScanReport()
            report.scannedAt = now
            report.logRetentionDays = logRetentionDays

            // 1-3. 内存、压缩池与 Swap（原生 sysctl / Mach，零子进程）
            readMemoryStats(into: &report)
            let measuredSwap = readSwapUsageGB()
            if measuredSwap.isFinite && measuredSwap >= 0 { report.swapUsedGB = measuredSwap }

            // 4. 发热与负载
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: report.thermalStateString = L("正常", "Normal")
            case .fair: report.thermalStateString = L("微热", "Warm")
            case .serious: report.thermalStateString = L("较高 (可能降频)", "High (may throttle)")
            case .critical: report.thermalStateString = L("严重过热", "Critical heat")
            @unknown default: report.thermalStateString = L("正常", "Normal")
            }
            var loadavg = [Double](repeating: 0.0, count: 3)
            getloadavg(&loadavg, 3)
            report.loadAvg1m = loadavg[0]
            report.loadAvg5m = loadavg[1]

            // 5. 磁盘剩余
            if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: "/"),
               let freeBytes = attrs[.systemFreeSize] as? Int64,
               let totalBytes = attrs[.systemSize] as? Int64 {
                report.diskFreeGB = Double(freeBytes) / 1_073_741_824.0
                report.diskTotalGB = Double(totalBytes) / 1_073_741_824.0
                if report.diskTotalGB > 0 { report.diskFreePct = report.diskFreeGB / report.diskTotalGB * 100.0 }
            }

            let isFull = mode == .full
            let autoClean = UserDefaults.standard.bool(forKey: "autoCleanEnabled")

            // 6. NPX 与 AI 工具目录盘点（主扫描默认走独立异步队列缓存；CLI --diagnose/--json 传 syncDisk=true）
            if isFull {
                if syncDisk {
                    report.npxCacheMB = npxCacheSizeMB()
                    let disk = scanDisk()
                    report.disk = disk.items
                    report.diskTotalAIGB = disk.totalGB
                    report.diskScanned = true
                } else {
                    report.npxCacheMB = cachedNPXCacheMB()
                    let disk = cachedDisk()
                    report.disk = disk.items
                    report.diskTotalAIGB = disk.totalGB
                    report.diskScanned = disk.ready
                }
            }

            // 7. 进程表 + 会话计数 + 孤儿候选
            let procs = readProcs()
            let counts = countSessions(procs)
            let serviceKeys = serviceDefinitions.map { $0.key }

            if isFull {
                let allSessionPids = Array(Set(counts.pids.values.flatMap { $0 }))
                let sessionCwds = cwds(of: allSessionPids)
                report.aiMemory = aiTracker.sample(procs: procs, swapGB: measuredSwap, now: now, cwds: sessionCwds)
            }

            if isFull || autoClean {
                for p in procs.values where p.ppid != 1 {
                    let lower = p.cmd.lowercased()
                    if ProcessScanner.isClaudeCLISession(cmd: p.cmd) || ProcessScanner.isCodexCLISession(cmd: p.cmd)
                        || ProcessScanner.isAgyCLISession(cmd: p.cmd) || ProcessScanner.isGrokCLISession(cmd: p.cmd) { continue }
                    if Self.isMCPServerCommand(lower, serviceKeys: serviceKeys) {
                        report.activeMCPProcessCount += 1
                        report.activeMCPTotalMemMB += p.memMB
                    }
                }

                // 仅当存在 ppid==1 且命中 MCP 特征的候选进程时才调用 lsof，避免每轮无谓全系统扫描
                let orphanCandidates = procs.values.filter { $0.ppid == 1 && Self.isMCPServerCommand($0.cmd.lowercased(), serviceKeys: serviceKeys) }
                var listeningPids = Set<Int>()
                if !orphanCandidates.isEmpty {
                    let lsofOut = execBinary("/usr/sbin/lsof", ["-iTCP", "-sTCP:LISTEN", "-n", "-P"], timeout: 8)
                    for line in lsofOut.components(separatedBy: "\n").dropFirst() {
                        let cols = line.split(whereSeparator: { $0.isWhitespace })
                        if cols.count >= 2, let pid = Int(cols[1]) { listeningPids.insert(pid) }
                    }
                }

                let launchdTokens = orphanCandidates.isEmpty ? [] : launchdProtectedTokens()
                var orphanRoots = Set<Int>()
                var protectedList: [ProtectedProc] = []
                for p in orphanCandidates {
                    if listeningPids.contains(p.pid) {
                        protectedList.append(ProtectedProc(pid: p.pid, cmd: p.cmd, memMB: p.memMB, reason: L("在监听端口（可能还有客户端会连）", "Listening on a port (a client may connect)")))
                        continue
                    }
                    if let hit = whitelist.first(where: { p.cmd.contains($0) }) {
                        protectedList.append(ProtectedProc(pid: p.pid, cmd: p.cmd, memMB: p.memMB, reason: L("白名单：\(hit)", "Allowlisted: \(hit)")))
                        continue
                    }
                    if let hit = launchdTokens.first(where: { p.cmd.contains($0.token) }) {
                        protectedList.append(ProtectedProc(pid: p.pid, cmd: p.cmd, memMB: p.memMB, reason: L("launchd 托管：\(hit.label)", "launchd-managed: \(hit.label)")))
                        continue
                    }
                    orphanRoots.insert(p.pid)
                }
                report.protected = protectedList.sorted { $0.memMB > $1.memMB }
                var allOrphans = orphanRoots
                var stack = Array(orphanRoots)
                while let curr = stack.popLast() {
                    for (pid, p) in procs where p.ppid == curr && !allOrphans.contains(pid) {
                        allOrphans.insert(pid)
                        stack.append(pid)
                    }
                }
                var groupMap: [String: (count: Int, mem: Double, pids: [Int])] = [:]
                for pid in allOrphans {
                    guard let p = procs[pid] else { continue }
                    let lower = p.cmd.lowercased()
                    let name = serviceDefinitions.first(where: { lower.contains($0.key) })?.name ?? L("其他已退出 AI 进程", "Other exited AI process")
                    var g = groupMap[name, default: (0, 0.0, [])]
                    g.count += 1
                    g.mem += p.memMB
                    g.pids.append(pid)
                    groupMap[name] = g
                }
                report.orphanedGroups = groupMap.map { ServiceGroup(serviceName: $0.key, processCount: $0.value.count, totalMemMB: $0.value.mem, pids: $0.value.pids) }
                    .sorted { $0.totalMemMB > $1.totalMemMB }
                report.orphans = allOrphans.compactMap { pid -> OrphanProc? in
                    guard let p = procs[pid] else { return nil }
                    let lower = p.cmd.lowercased()
                    let name = serviceDefinitions.first(where: { lower.contains($0.key) })?.name ?? L("其他已退出 AI 进程", "Other exited AI process")
                    return OrphanProc(pid: pid, cmd: p.cmd, memMB: p.memMB, service: name, startTime: AIMemoryTracker.procStartTime(pid: pid))
                }.sorted { $0.memMB > $1.memMB }
                report.allOrphanPids = Array(allOrphans)
                report.totalOrphanCount = allOrphans.count
                report.totalOrphanMemMB = report.orphanedGroups.reduce(0.0) { $0 + $1.totalMemMB }
            }

            // 8. 外部开关 / Keychain / CLI 状态快照（供 UI 零 IPC 读取）
            let bridge = StatuslineBridge.shared
            report.claudeInstalled = bridge.toolInstalled(.claude) || !Self.claudeConfigDirs(home: home, env: env).isEmpty
            report.agyInstalled = bridge.toolInstalled(.agy)
            report.claudeBridgeConnected = report.claudeInstalled && bridge.isConnected(.claude)
            report.agyBridgeConnected = report.agyInstalled && bridge.isConnected(.agy)
            report.hooksConnected = report.claudeInstalled && bridge.hooksConnected()

            // 9. Token 遥测 + 各平台额度 + API Key 调用 + 会话上下文 / 待处理
            if isFull {
                report.tokens = scanTokens()
                report.cliUsage = scanCLIUsage(claude: report.tokens)
                report.sessions = scanSessions(now: now)
            }
            report.detectedLLMs = withQuotaSamples(detectAllLLMRuntimes(counts, includeDetails: isFull,
                                                                        claudeLinked: report.claudeBridgeConnected,
                                                                        agyLinked: report.agyBridgeConnected))
            report.api = scanAPI(includeCoverage: isFull)
            if isFull {
                report.registeredUsageKeys = OfficialQuota.shared.registered()
                report.officialCLIStates = Dictionary(uniqueKeysWithValues: OfficialCLI.allCases.map { ($0, OfficialQuota.shared.state($0)) })
                report.officialCLIBinaries = Set(OfficialCLI.allCases.filter { OfficialQuota.binary($0.bin) != nil })
            }
            report.pending = report.hooksConnected ? scanPending(now: now) : []
            return report
        }
    }

    /// 统一在出口处记额度采样并回填"近期速度"
    func withQuotaSamples(_ llms: [DetectedLLMRuntime]) -> [DetectedLLMRuntime] {
        let now = Date().timeIntervalSince1970
        loadSamples()
        Self.archiveFinals(&qsamples, now: now)
        let out = llms.map { var l = $0; sampleLLMQuotas(&l, now: now); return l }
        saveSamplesIfDue(now)      // 整轮记完再落盘，别让同一轮后面的键等下一个周期
        return out
    }

    var diskCache: (at: TimeInterval, items: [DiskItem], totalGB: Double)? = nil
    var codexFileCache: [String: (mtime: TimeInterval, parsed: CodexParse)] = [:]
    let remoteLock = NSLock()
    var remoteInFlight = false
    var remoteCodex: (at: TimeInterval, ok: Bool, parsed: CodexParse) = (0, false, CodexParse())
    let orcaLock = NSLock()
    var orcaInFlight = false
    var orcaCLICache: (at: TimeInterval, json: [String: Any]?) = (0, nil)
    var codexCandidates: (at: TimeInterval, paths: [String]) = (0, [])
    var grokQuotaCache: (mtime: TimeInterval, size: UInt64, weekly: QuotaWindow?, tier: String)? = nil
    // 会话 cwd/启动时长按原生 proc_pidinfo 采集，缓存 10s 减少重复系统调用
    var sessionCache: [String: (at: TimeInterval, pids: [Int], infos: [SessionInfo])] = [:]
    var codexUsageStates: [String: CodexUsageFileState] = [:]
    var codexBaseline: [String: (day: TimeInterval, usage: CLIUsage)] = [:]
    var planCache: (mtime: TimeInterval, plans: [String: PlanLimit])? = nil
    var priceCache: (mtime: TimeInterval, table: PriceTable)? = nil
    var apiCalls: [APICall] = []
    var apiFile = FileParseState()          // 只用 mtime/size/parsedOffset/head
    var healthCache: (at: TimeInterval, running: Bool, calls: Int)? = nil
    /// 每个额度窗口按时间记若干 (时刻, 已用%)，用来算近期速度。
    /// 键里带量化重置点（300s 桶）→ 窗口一换就是新键，且小幅漂移不会打碎采样。
    var qsamples: [String: [(t: TimeInterval, pct: Int)]] = [:]
    var qsamplesLoaded = false
    var qsamplesSavedAt: TimeInterval = 0
    var coverageCache: (at: TimeInterval, cov: ProxyCoverage)? = nil
    // 连续两次扫描都在、启动时刻一致且已孤儿 minSeconds 以上，才允许静默清理
    var orphanFirstSeen: [Int: (at: TimeInterval, cmd: String, startTime: UInt64)] = [:]
}
