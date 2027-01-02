import Cocoa
import Darwin
import Foundation

/// 内存压力的短小、稳定表示。`unknown` 只表示这次未能从系统拿到信号，
/// 不会把未知伪装成正常。
internal enum AIMemoryPressure: String, Equatable {
    case unknown
    case normal
    case warning
    case critical

    var shortLabel: String {
        switch self {
        case .unknown: return L("未知", "Unknown")
        case .normal: return L("正常", "Normal")
        case .warning: return L("偏紧", "Warning")
        case .critical: return L("紧张", "Critical")
        }
    }
}

internal enum AISwapTrend: String, Equatable {
    case unknown
    case rising
    case falling
    case steady

    var symbol: String {
        switch self {
        case .unknown: return "—"
        case .rising: return "↑"
        case .falling: return "↓"
        case .steady: return "→"
        }
    }
}

internal struct AIMemoryProcess: Identifiable, Equatable {
    let pid: Int
    let id: Int
    let rssMB: Double
    /// `nil` means proc_pid_rusage was unavailable for this process. This is
    /// deliberately separate from RSS: neither one is silently substituted for
    /// the other or described as system physical memory.
    let physicalFootprintMB: Double?
    let growthMB: Double?
    let abnormalGrowth: Bool

    init(pid: Int, rssMB: Double, physicalFootprintMB: Double?, growthMB: Double?, abnormalGrowth: Bool) {
        self.pid = pid
        self.id = pid
        self.rssMB = rssMB
        self.physicalFootprintMB = physicalFootprintMB
        self.growthMB = growthMB
        self.abnormalGrowth = abnormalGrowth
    }
}

internal struct AIMemorySession: Identifiable, Equatable {
    let pid: Int
    let id: Int
    let kind: String
    /// 会话工作目录（用于显示项目名，空则回退 `#pid`）
    let cwd: String
    let rssMB: Double
    /// Sum of the per-process `ri_phys_footprint` observations for this tree.
    /// It is explicitly a process-footprint total, not a measurement of host
    /// physical memory (shared pages can make process totals overlap).
    let physicalFootprintMB: Double?
    let processes: [AIMemoryProcess]
}

internal struct AIMCPBranch: Identifiable, Equatable {
    let id: String
    let tool: String
    let sessionPID: Int
    let pid: Int
    let running: Bool
    let rssMB: Double
}

internal struct AIMCPDuplicate: Identifiable, Equatable {
    let id: String
    let tool: String
    let sessionPID: Int
    let branches: [AIMCPBranch]
}

internal struct AIMemorySnapshot: Equatable {
    let pressure: AIMemoryPressure
    let swapGB: Double?
    let swapDeltaGB: Double?
    let swapTrend: AISwapTrend
    let sessions: [AIMemorySession]
    let mcpDuplicates: [AIMCPDuplicate]
    let sampledAt: TimeInterval

    static let empty = AIMemorySnapshot(
        pressure: .unknown,
        swapGB: nil,
        swapDeltaGB: nil,
        swapTrend: .unknown,
        sessions: [],
        mcpDuplicates: [],
        sampledAt: 0
    )
}

/// AI 进程的只读内存采样器。它只消费已有 `RawProc` 快照，另外对少量候选
/// PID 读取 `ri_phys_footprint`；采用 60–300s 滑动基线识别持续增长，不执行 kill、
/// 不触碰命令行中的凭据，也不改系统状态。
internal final class AIMemoryTracker {
    private struct SamplePoint {
        let at: TimeInterval
        let metricMB: Double
        let started: UInt64
    }

    private struct SwapPoint {
        let at: TimeInterval
        let swapGB: Double
    }

    private static let minBaselineAge: TimeInterval = 60
    private static let maxBaselineAge: TimeInterval = 300

    private var swapHistory: [SwapPoint] = []
    private var history: [Int: [SamplePoint]] = [:]
    private let offline: Bool
    init(offline: Bool = false) { self.offline = offline }

    func sample(procs: [Int: ProcessScanner.RawProc], swapGB: Double, now: TimeInterval = Date().timeIntervalSince1970,
                cwds: [Int: String] = [:]) -> AIMemorySnapshot {
        let validSwap = swapGB.isFinite && swapGB >= 0 ? swapGB : nil
        swapHistory.removeAll { now - $0.at > Self.maxBaselineAge || $0.at > now }
        let swapDelta: Double?
        let trend: AISwapTrend
        if let validSwap,
           let baseline = swapHistory.first(where: { now - $0.at >= Self.minBaselineAge && now - $0.at <= Self.maxBaselineAge }) {
            let d = validSwap - baseline.swapGB
            swapDelta = d
            trend = abs(d) < 0.05 ? .steady : (d > 0 ? .rising : .falling)
        } else {
            swapDelta = nil
            trend = .unknown
        }
        if let validSwap { swapHistory.append(SwapPoint(at: now, swapGB: validSwap)) }

        let byPID = procs
        let children = Dictionary(grouping: procs.values, by: { $0.ppid }).mapValues { $0.map(\.pid) }
        let ai = Array(procs.values).filter { Self.aiKind($0.cmd) != nil }
        let roots = ai.filter { proc in
            var parent = proc.ppid
            var hops = 0
            while parent > 1 && hops < 64 {
                guard let ancestor = byPID[parent] else { break }
                if Self.aiKind(ancestor.cmd) != nil { return false }
                parent = ancestor.ppid
                hops += 1
            }
            return true
        }.sorted { $0.pid < $1.pid }

        var sessions: [AIMemorySession] = []
        var nextHistory: [Int: [SamplePoint]] = [:]
        for root in roots {
            let tree = Self.tree(rootPID: root.pid, children: children)
            let rows = tree.compactMap { pid -> AIMemoryProcess? in
                guard let p = byPID[pid] else { return nil }
                let usage = offline ? nil : Self.usage(pid: pid)
                let footprint = usage?.mb
                let metric = footprint ?? max(0, p.memMB)
                var growth: Double?
                var abnormal = false
                if let started = usage?.started, started > 0 {
                    var pts = (history[pid] ?? []).filter { $0.started == started && now - $0.at <= Self.maxBaselineAge && $0.at <= now }
                    if let base = pts.first(where: { now - $0.at >= Self.minBaselineAge }) {
                        let delta = metric - base.metricMB
                        let dtMin = max(1.0, (now - base.at) / 60.0)
                        let ratePerMin = delta / dtMin
                        growth = delta
                        abnormal = (delta >= 128 && ratePerMin >= 32) || delta >= 256
                    }
                    pts.append(SamplePoint(at: now, metricMB: metric, started: started))
                    if pts.count > 20 { pts = Array(pts.suffix(20)) }
                    nextHistory[pid] = pts
                }
                return AIMemoryProcess(pid: pid, rssMB: max(0, p.memMB),
                                       physicalFootprintMB: footprint, growthMB: growth, abnormalGrowth: abnormal)
            }.sorted { lhs, rhs in
                let lm = lhs.physicalFootprintMB ?? lhs.rssMB
                let rm = rhs.physicalFootprintMB ?? rhs.rssMB
                if lm != rm { return lm > rm }
                return lhs.pid < rhs.pid
            }
            guard !rows.isEmpty else { continue }
            let rss = rows.reduce(0) { $0 + $1.rssMB }
            let footprints = rows.compactMap { $0.physicalFootprintMB }
            sessions.append(AIMemorySession(pid: root.pid, id: root.pid, kind: Self.aiKind(root.cmd) ?? "AI",
                                            cwd: cwds[root.pid] ?? "",
                                            rssMB: rss, physicalFootprintMB: footprints.isEmpty ? nil : footprints.reduce(0, +),
                                            processes: rows))
        }

        var duplicates: [AIMCPDuplicate] = []
        for session in sessions {
            let candidates = session.processes.compactMap { p -> (tool: String, proc: AIMemoryProcess)? in
                guard let raw = byPID[p.pid], let tool = Self.mcpToolName(raw.cmd) else { return nil }
                return (tool, p)
            }
            let grouped = Dictionary(grouping: candidates, by: { $0.tool })
            for (tool, items) in grouped where items.count > 1 {
                // 启动器与其拉起的服务进程属于同一条分支，只统计各分支顶层进程。
                let rootsForTool = items.filter { item in
                    !items.contains { other in
                        other.proc.pid != item.proc.pid && Self.isAncestor(other.proc.pid, item.proc.pid, in: byPID)
                    }
                }
                let branches = rootsForTool.map { item -> AIMCPBranch in
                    AIMCPBranch(id: "\(session.pid):\(tool):\(item.proc.pid)", tool: tool,
                                sessionPID: session.pid, pid: item.proc.pid,
                                running: true, rssMB: item.proc.rssMB)
                }
                if branches.count > 1 {
                    duplicates.append(AIMCPDuplicate(id: "\(session.pid):\(tool)", tool: tool,
                                                     sessionPID: session.pid, branches: branches.sorted { $0.pid < $1.pid }))
                }
            }
        }

        history = nextHistory
        return AIMemorySnapshot(pressure: offline ? .unknown : Self.readMemoryPressure(), swapGB: validSwap, swapDeltaGB: swapDelta,
                                swapTrend: trend, sessions: sessions.sorted { ($0.physicalFootprintMB ?? $0.rssMB) > ($1.physicalFootprintMB ?? $1.rssMB) },
                                mcpDuplicates: duplicates.sorted { $0.tool < $1.tool }, sampledAt: now)
    }

    /// 离线、无副作用的确定性自测；不读取进程表、不启动命令、不写文件。
    static func selfTest() -> Bool {
        let t0: TimeInterval = 1_790_000_000
        let root = ProcessScanner.RawProc(pid: 10, ppid: 1, memMB: 100, cmd: "/usr/local/bin/codex")
        let child = ProcessScanner.RawProc(pid: 11, ppid: 10, memMB: 40, cmd: "npx -y @modelcontextprotocol/server-filesystem /tmp")
        let second = ProcessScanner.RawProc(pid: 12, ppid: 10, memMB: 45, cmd: "npx -y @modelcontextprotocol/server-filesystem /var")
        let server = ProcessScanner.RawProc(pid: 13, ppid: 11, memMB: 20, cmd: "node /x/@modelcontextprotocol/server-filesystem/index.js")
        let tracker = AIMemoryTracker(offline: true)
        let first = tracker.sample(procs: [10: root, 11: child, 12: second, 13: server], swapGB: 1.0, now: t0, cwds: [10: "/Users/x/app"])
        let shortGap = tracker.sample(procs: [10: root, 11: child, 12: second, 13: server], swapGB: 1.2, now: t0 + 8, cwds: [10: "/Users/x/app"])
        let minGap = tracker.sample(procs: [10: root, 11: child, 12: second, 13: server], swapGB: 1.25, now: t0 + 70, cwds: [10: "/Users/x/app"])
        guard first.sessions.count == 1, first.sessions[0].processes.count == 4,
              first.sessions[0].cwd == "/Users/x/app",
              first.mcpDuplicates.count == 1, first.mcpDuplicates[0].tool == "filesystem",
              first.mcpDuplicates[0].branches.count == 2,
              shortGap.swapDeltaGB == nil,
              minGap.swapTrend == .rising, abs((minGap.swapDeltaGB ?? 0) - 0.25) < 1e-6 else { return false }
        let unloaded = tracker.sample(procs: [:], swapGB: .nan, now: t0 + 80)
        return unloaded.swapGB == nil
            && aiKind("/bin/zsh -c echo /test/codex") == nil
            && aiKind("/usr/bin/env node --max-old-space-size=4096 /tmp/codex.js") == "Codex"
            && aiKind("/opt/homebrew/bin/agy chat") == "Gemini"
            && aiKind("/usr/local/bin/grok") == "Grok"
            && aiKind("/usr/local/bin/kimi") == "Kimi"
            && aiKind("node codex mcp-server") == nil
            && mcpToolName("node @modelcontextprotocol/server-memory/dist/index.js") == "memory"
            && mcpToolName("npm exec chrome-devtools-mcp@latest") == "chrome-devtools"
            && mcpToolName("node /x/playwright-mcp/index.js") == "playwright"
            && mcpToolName("node /x/@modelcontextprotocol/sdk/dist/client.js") == nil
    }

    static func aiKind(_ command: String) -> String? {
        let t = command.trimmingCharacters(in: .whitespaces)
        guard !ProcessScanner.isShellWrapper(t) else { return nil }
        let lower = t.lowercased()
        if lower.contains("mcp-server") || lower.contains("grep ") { return nil }
        var tokens = t.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return nil }
        // 跳过 `/usr/bin/env` 及其选项，再跳过 node/python 的 `-*` 运行参数
        if (tokens[0].split(separator: "/").last?.lowercased() ?? "") == "env" {
            tokens.removeFirst()
            while let first = tokens.first, first.hasPrefix("-") || first.contains("=") { tokens.removeFirst() }
        }
        guard let first = tokens.first?.split(separator: "/").last else { return nil }
        var name = first.lowercased()
        if ["node", "python3", "python", "bun", "deno"].contains(name) {
            tokens.removeFirst()
            while let next = tokens.first, next.hasPrefix("-") { tokens.removeFirst() }
            name = tokens.first?.split(separator: "/").last?.lowercased() ?? ""
        }
        if name.contains("codex-darwin") || name.contains("cua_node") { return nil }
        switch name {
        case "claude": return "Claude"
        case "codex", "codex.js": return "Codex"
        case "agy": return "Gemini"
        case "grok": return "Grok"
        case "kimi": return "Kimi"
        default: return nil
        }
    }

    private static func tree(rootPID: Int, children: [Int: [Int]]) -> [Int] {
        var seen = Set<Int>(), out = [Int](), queue = [rootPID]
        while let pid = queue.popLast() {
            if !seen.insert(pid).inserted { continue }
            out.append(pid)
            if let next = children[pid] { queue.append(contentsOf: next) }
        }
        return out
    }

    private static func isAncestor(_ ancestor: Int, _ child: Int, in procs: [Int: ProcessScanner.RawProc]) -> Bool {
        var current = procs[child]?.ppid ?? 1
        var hops = 0
        while current > 1 && hops < 64 {
            if current == ancestor { return true }
            current = procs[current]?.ppid ?? 1
            hops += 1
        }
        return false
    }

    /// 通用开源 MCP 工具名提取：不硬编码任何个人私有目录或服务清单。
    static func mcpToolName(_ command: String) -> String? {
        let lower = String(command.prefix(500)).lowercased()
        let runner = ["node", "npm", "npx", "python", "uv", "bun", "deno"].contains { lower.contains($0) }
        let signature = lower.contains("mcp") || lower.contains("modelcontextprotocol/server-")
        guard !ProcessScanner.isShellWrapper(lower), runner, signature else { return nil }
        if let r = lower.range(of: #"@modelcontextprotocol/server-([a-z0-9_-]+)"#, options: .regularExpression) {
            return String(lower[r]).replacingOccurrences(of: "@modelcontextprotocol/server-", with: "")
        }
        if let r = lower.range(of: #"([a-z0-9][a-z0-9._-]{1,40})-mcp(?:-[a-z0-9_-]+)?"#, options: .regularExpression) {
            let token = String(lower[r])
            return token.replacingOccurrences(of: #"-mcp.*$"#, with: "", options: .regularExpression)
        }
        if let r = lower.range(of: #"mcp-server-([a-z0-9_-]+)"#, options: .regularExpression) {
            return String(lower[r]).replacingOccurrences(of: "mcp-server-", with: "")
        }
        for key in ["chrome-devtools", "playwright", "notebooklm", "xcodebuildmcp", "context7", "obsidian", "figma", "apple-docs"] {
            if lower.contains(key) { return key }
        }
        return nil
    }

    private static func readMemoryPressure() -> AIMemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .unknown }
        switch level {
        case 1: return .normal
        case 2: return .warning
        case 4: return .critical
        default: return .unknown
        }
    }

    /// 安全读取进程启动时间戳（`ri_proc_start_abstime`），供 Reaper 防同命令 PID 复用。
    static func procStartTime(pid: Int) -> UInt64? {
        guard let started = usage(pid: pid)?.started, started > 0 else { return nil }
        return started
    }

    private static func usage(pid: Int) -> (mb: Double, started: UInt64)? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutableBytes(of: &usage) { bytes -> Int32 in
            guard let base = bytes.baseAddress else { return -1 }
            // `rusage_info_t` 是 void*；用整块结构体字节缓冲区传递指针，避免 capacity:1 的 strict aliasing UB。
            return proc_pid_rusage(Int32(pid), Int32(RUSAGE_INFO_V4), base.assumingMemoryBound(to: rusage_info_t?.self))
        }
        guard result == 0 else { return nil }
        let bytes = Double(usage.ri_phys_footprint)
        return (bytes / (1024.0 * 1024.0), usage.ri_proc_start_abstime)
    }
}
