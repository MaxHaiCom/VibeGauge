import Foundation
import os
import Darwin

// MARK: - 网络数据模型

public struct AIExitStatus: Identifiable, Equatable {
    public let id: String
    public var name: String
    public var host: String
    public var ip: String = ""
    public var loc: String = ""
    public var colo: String = ""
    public var latencyMS: Int = 0
    public var attemptedAt: TimeInterval = 0
    public var capturedAt: TimeInterval = 0
    public var detailText: String = ""
    public var error: String = ""
    public var changed: Bool = false
    public var previousIP: String = ""
    public var previousAt: TimeInterval = 0
    public var changedNewIP: String = ""
    public var isGemini: Bool = false

    public init(id: String, name: String, host: String, isGemini: Bool = false) {
        self.id = id; self.name = name; self.host = host; self.isGemini = isGemini
    }
}

public struct ProxyGroupStatus: Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let type: String
    public let now: String
}

public struct AIConnectionStatus: Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public var count: Int = 0
    public var chains: [String] = []
    public var rules: [String] = []
}

public struct ProxyKernelStatus: Equatable {
    public var running = false
    public var version = ""
    public var error = ""
    public var connectionsAvailable = false
    public var groups: [ProxyGroupStatus] = []
    public var connections: [AIConnectionStatus] = []
}

public struct LocalNetworkStatus: Equatable {
    public var gateway = ""
    public var interfaceName = ""
    public var ipv4 = ""
    public var ipv6 = ""
    public var dnsServers: [String] = []
    public var wifiName = ""
    public var tailscaleIP = ""
    public var uploadBPS: Double?
    public var downloadBPS: Double?
    public var capturedAt: TimeInterval = 0
}

public enum DNSLeakVerdict: String, Equatable {
    case domesticWarning = "DNS 可能漏到国内 ⚠️"
    case proxyOK = "DNS 走代理内核 ✓"
    case unknown = "DNS 查不到（本机 resolver 无法判断）"

    public var localizedDescription: String {
        switch self {
        case .domesticWarning: return L("DNS 可能漏到国内 ⚠️", "DNS may leak to a domestic resolver ⚠️")
        case .proxyOK: return L("DNS 走代理内核 ✓", "DNS uses the proxy core ✓")
        case .unknown: return L("DNS 查不到（本机 resolver 无法判断）", "DNS unavailable (cannot determine from local resolver)")
        }
    }
}

public struct LeakCheckStatus: Equatable {
    public var ipv6Blocked: Bool?
    public var ipv6Country = ""
    public var ipv6Message = L("未检测", "Not checked")
    public var dnsVerdict: DNSLeakVerdict = .unknown
    public var checkedAt: TimeInterval = 0
}

public struct NetworkSnapshot: Equatable {
    public var aiExits: [AIExitStatus] = []
    public var proxy = ProxyKernelStatus()
    public var local = LocalNetworkStatus()
    public var leak = LeakCheckStatus()
    public var capturedAt: TimeInterval = 0
    public var isRefreshing = false
    public init() {}
}

public struct ExitChangeEvent: Equatable {
    public let aiName: String
    public let oldIP: String
    public let newIP: String
    public let oldLoc: String
    public let newLoc: String
    public let changedAt: TimeInterval

    public var isCountryChange: Bool { !oldLoc.isEmpty && !newLoc.isEmpty && oldLoc != newLoc }
}

// MARK: - 纯函数（网络自测与 UI 共用）

/// Cloudflare trace 是键值行；只接受同时有出口 IP 的响应，缺字段时明确显示查不到。
public func parseTrace(_ text: String) -> (ip: String, loc: String, colo: String)? {
    var values: [String: String] = [:]
    for line in text.components(separatedBy: .newlines) {
        let pair = line.split(separator: "=", maxSplits: 1).map(String.init)
        guard pair.count == 2 else { continue }
        values[pair[0].trimmingCharacters(in: .whitespacesAndNewlines)] = pair[1].trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let ip = values["ip"], isValidIP(ip), let loc = values["loc"], !loc.isEmpty,
          let colo = values["colo"], !colo.isEmpty else { return nil }
    return (ip, loc, colo)
}

func isValidIP(_ value: String) -> Bool {
    if !value.contains(":") {
        var address = in_addr()
        return value.withCString { inet_pton(AF_INET, $0, &address) == 1 }
    }
    guard value.contains(":") else { return false }
    var address = in6_addr()
    return value.withCString { inet_pton(AF_INET6, $0, &address) == 1 }
}

public func rate(prev: UInt64, cur: UInt64, dt: TimeInterval) -> Double? {
    guard dt.isFinite, dt > 0, cur >= prev else { return nil } // 回绕或网卡重置不能显示成负速率；采样间隔由后台调度保证至少 2 秒
    return Double(cur - prev) / dt
}

public func rate(prev: Int64, cur: Int64, dt: TimeInterval) -> Double? {
    guard prev >= 0, cur >= 0 else { return nil }
    return rate(prev: UInt64(prev), cur: UInt64(cur), dt: dt)
}

/// 198.18.0.0/15 是代理软件 fake-ip 专用网段，本身就说明 DNS 被代理接管；
/// 127.0.0.1 只说明是本机的解析器 —— 可能是代理内核，也可能是转发给运营商的 dnsmasq，判断不了就说判断不了。
public func dnsVerdict(_ nameservers: [String]) -> DNSLeakVerdict {
    let domestic: Set<String> = ["223.5.5.5", "223.6.6.6", "119.29.29.29", "114.114.114.114", "180.76.76.76", "1.12.12.12", "120.53.53.53"]
    let normalized = nameservers.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")) }
    guard !normalized.isEmpty else { return .unknown }
    if normalized.contains(where: { domestic.contains($0) }) { return .domesticWarning }
    let valid = normalized.filter { isValidIP($0) }
    guard valid.count == normalized.count else { return .unknown }
    let proxy = valid.filter { ip in
        if ip.hasPrefix("127.") || ip == "::1" { return false }
        let p = ip.split(separator: ".").compactMap { Int($0) }
        if p.count == 4 {
            if p[0] == 198 && (p[1] == 18 || p[1] == 19) { return true }
            return false
        }
        return false
    }
    return proxy.count == valid.count ? .proxyOK : .unknown
}

/// `curl -6` 探测结果判定。本机没有公网 IPv6 时，macOS 会给 curl 合成 IPv4 映射地址（`::ffff:a.b.c.d`），
/// 请求实际走 IPv4 进代理隧道 —— 只有 trace 回显的出口 IP 本身是 IPv6，才说明 IPv6 真的绕过了隧道。
/// 没拿到响应时要看原因：只有 IPv4 同时是通的、且失败原因是「解析不到 AAAA / 连不上 / 超时」，才算 IPv6 被挡住；
/// 证书错误、IPv4 也不通（断网）之类 → 未知（blocked = nil），不能显示成「检查通过」。
public func ipv6Verdict(traceIP: String?, httpStatus: Int, curlExit: Int = 0, curlError: String = "",
                        ipv4Reachable: Bool = true) -> (blocked: Bool?, message: String) {
    if let ip = traceIP {
        return ip.contains(":") ? (false, L("IPv6 可直连（可能绕过代理隧道）⚠️", "IPv6 is directly reachable (may bypass the proxy tunnel) ⚠️")) : (true, L("无 IPv6 出口（探测走 IPv4 进隧道）✓", "No IPv6 egress (probe used IPv4 through the tunnel) ✓"))
    }
    if httpStatus > 0 { return (false, L("IPv6 可直连（响应无 trace）⚠️", "IPv6 is directly reachable (response had no trace) ⚠️")) }
    // 解析不到 AAAA / 连不上 / 超时：IPv6 流量没出去 = 没泄漏（分不清是被挡还是本来就没有 IPv6，文案不说「已阻断」）
    if ipv4Reachable, [6, 7, 28].contains(curlExit) { return (true, L("IPv6 无法直连（未发现泄漏）✓", "IPv6 can't connect directly (no leak) ✓")) }
    let why = curlError.isEmpty ? "curl \(curlExit)" : curlError
    return (nil, ipv4Reachable ? L("IPv6 检测失败：\(why)", "IPv6 check failed: \(why)")
                               : L("IPv6 未检测：IPv4 也不通，可能断网", "IPv6 not checked: IPv4 is down too (offline?)"))
}

public func exitChange(previous: AIExitStatus, current: AIExitStatus) -> ExitChangeEvent? {
    guard !previous.ip.isEmpty, !current.ip.isEmpty,
          previous.ip != current.ip || (!previous.loc.isEmpty && previous.loc != current.loc) else { return nil }
    return ExitChangeEvent(aiName: current.name, oldIP: previous.ip, newIP: current.ip,
                           oldLoc: previous.loc, newLoc: current.loc,
                           changedAt: current.capturedAt)
}

// MARK: - 后台网络采集

public final class NetworkScanner {
    public static let shared = NetworkScanner()

    private let lock = NSRecursiveLock()
    private let log = Logger(subsystem: "com.haifeng.vibegauge", category: "network")
    private let worker = DispatchQueue(label: "com.haifeng.vibegauge.network", qos: .utility)
    private let rateQueue = DispatchQueue(label: "com.haifeng.vibegauge.network.rate", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var rateTimer: DispatchSourceTimer?
    private var running = false
    private var panelVisible = false
    private var refreshInFlight = false
    private var snapshotCache = NetworkSnapshot()
    private var exitEvents: [ExitChangeEvent] = []
    private var lastTraceAt: TimeInterval = 0
    private var lastManualTraceAt: TimeInterval = 0
    private var lastProxyAt: TimeInterval = 0
    private var lastLocalAt: TimeInterval = 0
    private var lastLeakAt: TimeInterval = 0
    private var wifiDeviceCache: (at: TimeInterval, name: String)?
    private var previousCounters: (iface: String, input: UInt64, output: UInt64, at: TimeInterval)?
    private let defaults = UserDefaults.standard

    // 复用长生命周期 URLSession（关闭缓存/Cookie/重定向），消除高频新建销毁引起的 CFNetwork 碎片
    private static let clashSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.connectionProxyDictionary = [:]
        return URLSession(configuration: c, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()
    private static let probeSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    private struct Target {
        let id: String; let name: String; let host: String
        var url: URL { URL(string: "https://\(host)/cdn-cgi/trace")! }
    }

    private let targets = [
        Target(id: "claude", name: "Claude", host: "api.anthropic.com"),
        Target(id: "chatgpt", name: "ChatGPT/Codex", host: "chatgpt.com"),
        Target(id: "openai", name: "OpenAI API", host: "api.openai.com"),
        Target(id: "grok", name: "Grok", host: "grok.com")
    ]

    private init() {
        var initial = targets.map { AIExitStatus(id: $0.id, name: $0.name, host: $0.host) }
        initial.append(AIExitStatus(id: "gemini", name: "Gemini", host: "generativelanguage.googleapis.com", isGemini: true))
        snapshotCache.aiExits = initial
    }

    /// 启动后仅安排后台工作；面板关闭时暂停 2s 速率采样与 UI 专属探测。
    public func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        worker.async { [weak self] in self?.refresh(forceTrace: true, forceAll: true) }
        let t = DispatchSource.makeTimerSource(queue: worker)
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        lock.lock(); timer = t; lock.unlock()
    }

    /// 面板开关状态：关闭时停掉 2s 速率采样与本机/代理/泄漏轮询，仅在开启出口变化通知时低频探 trace。
    public func setPanelVisible(_ visible: Bool) {
        lock.lock()
        guard panelVisible != visible else { lock.unlock(); return }
        panelVisible = visible
        if visible {
            if rateTimer == nil {
                let rt = DispatchSource.makeTimerSource(queue: rateQueue)
                rt.schedule(deadline: .now(), repeating: 2)
                rt.setEventHandler { [weak self] in self?.sampleRate() }
                rt.resume()
                rateTimer = rt
            }
            lock.unlock()
            worker.async { [weak self] in self?.tick() }
        } else {
            rateTimer?.cancel()
            rateTimer = nil
            previousCounters = nil
            snapshotCache.local.downloadBPS = nil
            snapshotCache.local.uploadBPS = nil
            lock.unlock()
        }
    }

    public func snapshot() -> NetworkSnapshot {
        lock.lock(); defer { lock.unlock() }
        return snapshotCache
    }

    /// 手动重测只跳过 60 秒门槛，仍保留 10 秒防抖，防止按钮连点打满网络。
    public func forceRefresh() {
        let now = Date().timeIntervalSince1970
        lock.lock()
        guard now - lastManualTraceAt >= 10, !refreshInFlight else { lock.unlock(); return }
        lastManualTraceAt = now
        lock.unlock()
        worker.async { [weak self] in self?.refresh(forceTrace: true, forceAll: false) }
    }

    public func drainExitEvents() -> [ExitChangeEvent] {
        lock.lock(); defer { lock.unlock() }
        let out = exitEvents
        exitEvents.removeAll(keepingCapacity: true)
        return out
    }

    private func tick() {
        let now = Date().timeIntervalSince1970
        let exitNotify = defaults.object(forKey: "exitChangeNotifyEnabled") == nil ? true : defaults.bool(forKey: "exitChangeNotifyEnabled")
        lock.lock()
        let visible = panelVisible
        let doTrace = (visible && now - lastTraceAt >= 60) || (!visible && exitNotify && now - lastTraceAt >= 120)
        let doProxy = visible && now - lastProxyAt >= 10
        let doLocal = visible && now - lastLocalAt >= 30
        let doLeak = visible && now - lastLeakAt >= 600
        let busy = refreshInFlight
        lock.unlock()
        guard !busy, doTrace || doProxy || doLocal || doLeak else { return }
        refresh(forceTrace: doTrace, forceAll: false)
    }

    private func refresh(forceTrace: Bool, forceAll: Bool) {
        lock.lock()
        guard !refreshInFlight else { lock.unlock(); return }
        refreshInFlight = true
        snapshotCache.isRefreshing = true
        let visible = panelVisible
        let doProxy = forceAll || (visible && Date().timeIntervalSince1970 - lastProxyAt >= 10)
        let doLocal = forceAll || (visible && Date().timeIntervalSince1970 - lastLocalAt >= 30)
        let doLeak = forceAll || (visible && Date().timeIntervalSince1970 - lastLeakAt >= 600)
        lock.unlock()
        defer {
            lock.lock(); refreshInFlight = false; snapshotCache.isRefreshing = false; lock.unlock()
        }

        if forceTrace {
            let group = DispatchGroup()
            var results: [(Target, AIExitStatus)] = []
            let resultLock = NSLock()
            for target in targets {
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    let result = self.probe(target)
                    resultLock.lock(); results.append((target, result)); resultLock.unlock()
                    group.leave()
                }
            }
            group.wait()
            applyTrace(results)
            lock.lock(); lastTraceAt = Date().timeIntervalSince1970; lock.unlock()
        }
        if doProxy {
            let proxy = probeProxy()
            let doneAt = Date().timeIntervalSince1970
            lock.lock(); snapshotCache.proxy = proxy; lastProxyAt = doneAt; lock.unlock()
            applyGeminiConnections(proxy)
        }
        if doLocal {
            let local = probeLocal()
            let doneAt = Date().timeIntervalSince1970
            lock.lock()
            // 本机重扫与独立速率采样并发时，保留已有速率，避免一次较慢的 ifconfig 把速率清成采样中。
            var merged = local
            if snapshotCache.local.interfaceName == local.interfaceName {
                merged.downloadBPS = snapshotCache.local.downloadBPS
                merged.uploadBPS = snapshotCache.local.uploadBPS
            }
            snapshotCache.local = merged; lastLocalAt = doneAt; lock.unlock()
        }
        if doLeak {
            let leak = probeLeak()
            let doneAt = Date().timeIntervalSince1970
            lock.lock(); snapshotCache.leak = leak; lastLeakAt = doneAt; lock.unlock()
        }
        lock.lock(); snapshotCache.capturedAt = Date().timeIntervalSince1970; lock.unlock()
    }

    private func applyTrace(_ values: [(Target, AIExitStatus)]) {
        // UserDefaults 是文件/偏好存储，不能在快照锁内读写；先取一份数组，最后只短暂交换结果。
        lock.lock(); var exits = snapshotCache.aiExits; lock.unlock()
        var newEvents: [ExitChangeEvent] = []
        for (target, incoming) in values {
            guard let i = exits.firstIndex(where: { $0.id == target.id }) else { continue }
            var next = incoming
            if !incoming.error.isEmpty {
                // 失败时清空当前成功值，避免把上一次出口冒充成这次仍然有效；成功时间也不前移。
                exits[i].ip = ""; exits[i].loc = ""; exits[i].colo = ""; exits[i].latencyMS = 0
                exits[i].attemptedAt = incoming.attemptedAt; exits[i].error = incoming.error
                continue
            }
            let saved = defaults.dictionary(forKey: "vg.aiExit.\(target.name)")
            let old = saved?["ip"] as? String ?? defaults.string(forKey: "vg.aiExit.\(target.name)") ?? ""
            let previousLoc = saved?["loc"] as? String ?? ""
            var previous = AIExitStatus(id: target.id, name: target.name, host: target.host)
            previous.ip = old; previous.loc = previousLoc
            next.changed = exits[i].changed
            next.previousIP = exits[i].previousIP
            next.previousAt = exits[i].previousAt
            next.changedNewIP = exits[i].changedNewIP
            if let event = exitChange(previous: previous, current: incoming) {
                let changedAt = incoming.capturedAt
                next.changed = true; next.previousIP = old; next.previousAt = changedAt; next.changedNewIP = incoming.ip
                // 通知开关与十分钟冷却属于 AppDelegate；队列保留每次真实变化，关闭通知时不会吞掉状态。
                newEvents.append(event)
            }
            defaults.set(["ip": incoming.ip, "loc": incoming.loc, "capturedAt": incoming.capturedAt], forKey: "vg.aiExit.\(target.name)")
            exits[i] = next
        }
        lock.lock(); snapshotCache.aiExits = exits; exitEvents.append(contentsOf: newEvents); lock.unlock()
    }

    private func applyGeminiConnections(_ proxy: ProxyKernelStatus) {
        let connection = proxy.connections.first(where: { $0.name == "Gemini" })
        let detail: String
        let err: String
        if !proxy.error.isEmpty || !proxy.connectionsAvailable {
            detail = ""; err = L("查不到出口：代理连接表不可用", "Egress unavailable: proxy connection table unavailable")
        } else if connection?.count ?? 0 == 0 {
            detail = L("无活动连接，查不到出口", "No active connections; egress unavailable"); err = ""
        } else if connection?.chains.isEmpty != false {
            detail = L("有活动连接，但连接表未提供出站链路", "Active connections, but no egress chain in the connection table"); err = ""
        } else {
            detail = L("走出站：", "Egress: ") + connection!.chains.joined(separator: L("、", ", ")); err = ""
        }
        lock.lock(); defer { lock.unlock() }
        guard let i = snapshotCache.aiExits.firstIndex(where: { $0.id == "gemini" }) else { return }
        snapshotCache.aiExits[i].detailText = detail
        snapshotCache.aiExits[i].error = err
        snapshotCache.aiExits[i].capturedAt = Date().timeIntervalSince1970
    }

    private func probe(_ target: Target) -> AIExitStatus {
        var status = AIExitStatus(id: target.id, name: target.name, host: target.host)
        status.attemptedAt = Date().timeIntervalSince1970
        let started = Date().timeIntervalSince1970
        do {
            let text = try request(target.url, timeout: 8, headers: ["Connection": "close"])
            guard let trace = parseTrace(text) else { status.error = L("响应缺少有效的 ip / loc / colo 字段", "Response is missing valid ip / loc / colo fields"); return status }
            status.ip = trace.ip; status.loc = trace.loc; status.colo = trace.colo
            status.latencyMS = max(0, Int(((Date().timeIntervalSince1970 - started) * 1000).rounded()))
            status.capturedAt = Date().timeIntervalSince1970
        } catch { status.error = L("请求失败：\(error.localizedDescription)", "Request failed: \(error.localizedDescription)") }
        return status
    }

    private func probeProxy() -> ProxyKernelStatus {
        var result = ProxyKernelStatus()
        guard let base = clashBaseURL() else { result.error = L("未检测到代理内核（clash API 未开或端口不对）", "Proxy core not found (Clash API unavailable or wrong port)"); return result }
        do {
            let version = try jsonRequest(base, path: "/version")
            guard let versionText = (version["version"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) ?? (version["meta"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) else { throw ScanError.invalidResponse }
            result.running = true
            result.version = versionText
            let proxies = try jsonRequest(base, path: "/proxies")
            guard let all = proxies["proxies"] as? [String: Any] else { throw ScanError.invalidResponse }
            result.groups = all.compactMap { name, raw in
                guard let p = raw as? [String: Any], let type = p["type"] as? String,
                      ["Selector", "URLTest", "Fallback", "LoadBalance"].contains(type) else { return nil }
                return ProxyGroupStatus(name: name, type: type, now: p["now"] as? String ?? "")
            }.sorted { $0.name < $1.name }
            // `/connections` 失败或无连接时，不推翻已成功读取的 `/version` 与 `/proxies`，但单独标记连接表不可用
            if let connections = try? jsonRequest(base, path: "/connections"),
               let parsed = NetworkScanner.parseConnections(connections) {
                result.connections = parsed
                result.connectionsAvailable = true
            }
        } catch { result.error = L("未检测到代理内核（clash API 未开或端口不对）", "Proxy core not found (Clash API unavailable or wrong port)") }
        return result
    }

    public static func parseConnections(_ json: [String: Any]) -> [AIConnectionStatus]? {
        // 先匹配 api.openai.com，再匹配 openai.com，避免 API 流量被归到 ChatGPT。
        let suffixes: [(String, [String])] = [("Claude", ["anthropic.com", "claude.ai"]), ("OpenAI API", ["api.openai.com"]),
                                               ("ChatGPT/Codex", ["chatgpt.com", "openai.com"]), ("Grok", ["x.ai", "grok.com"]),
                                               ("Gemini", ["googleapis.com", "gemini.google.com", "aistudio.google.com"])]
        var out = suffixes.map { AIConnectionStatus(name: $0.0) }
        if json["connections"] is NSNull { return out }
        guard let list = json["connections"] as? [[String: Any]] else { return nil }
        for c in list {
            let host = (((c["metadata"] as? [String: Any])?["host"] as? String) ?? (c["host"] as? String) ?? "")
                .lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            guard let i = suffixes.firstIndex(where: { $0.1.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) }) else { continue }
            out[i].count += 1
            if let chains = c["chains"] as? [String], !chains.isEmpty { out[i].chains.append(chains.joined(separator: " → ")) }
            let rule = (c["rule"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let payload = (c["rulePayload"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !rule.isEmpty && !payload.isEmpty { out[i].rules.append("\(rule):\(payload)") }
            else if !rule.isEmpty { out[i].rules.append(rule) }
            else if !payload.isEmpty { out[i].rules.append(payload) }
        }
        for i in out.indices {
            var seenChains = Set<String>(); out[i].chains = out[i].chains.filter { seenChains.insert($0).inserted }
            var seenRules = Set<String>(); out[i].rules = out[i].rules.filter { seenRules.insert($0).inserted }
        }
        return out
    }

    private func probeLocal() -> LocalNetworkStatus {
        var local = LocalNetworkStatus()
        let route = execute("/sbin/route", ["-n", "get", "default"], timeout: 3)
        for line in route.components(separatedBy: "\n") {
            let pair = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0] == "gateway" { local.gateway = pair[1] }
            if pair.count == 2, pair[0] == "interface" { local.interfaceName = pair[1] }
        }
        if !local.interfaceName.isEmpty {
            let ifconfig = execute("/sbin/ifconfig", [local.interfaceName], timeout: 3)
            for line in ifconfig.components(separatedBy: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("inet "), local.ipv4.isEmpty { local.ipv4 = t.split(separator: " ").dropFirst().first.map(String.init) ?? "" }
                if t.hasPrefix("inet6 ") {
                    let value = t.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    let candidate = value.components(separatedBy: "%").first ?? value
                    if Self.isGlobalIPv6(candidate) { local.ipv6 = candidate }
                }
            }
            let wifiIface = wifiHardwareDevice() ?? (local.interfaceName.hasPrefix("utun") ? "" : local.interfaceName)
            if !wifiIface.isEmpty {
                let wifi = execute("/usr/sbin/networksetup", ["-getairportnetwork", wifiIface], timeout: 3)
                local.wifiName = Self.parseWiFiName(wifi)
            }
        }
        let dns = execute("/usr/sbin/scutil", ["--dns"], timeout: 3)
        local.dnsServers = NetworkScanner.parseDNS(dns)
        local.tailscaleIP = tailscaleIP() ?? ""
        local.capturedAt = Date().timeIntervalSince1970
        return local
    }

    private func wifiHardwareDevice() -> String? {
        let now = Date().timeIntervalSince1970
        lock.lock()
        if let cached = wifiDeviceCache, (!cached.name.isEmpty || now - cached.at < 60) {
            lock.unlock()
            return cached.name.isEmpty ? nil : cached.name
        }
        lock.unlock()
        let out = execute("/usr/sbin/networksetup", ["-listallhardwareports"], timeout: 3)
        let lines = out.components(separatedBy: "\n")
        var found = ""
        for i in lines.indices where lines[i].contains("Hardware Port: Wi-Fi") || lines[i].contains("Hardware Port: AirPort") {
            if i + 1 < lines.count, lines[i + 1].hasPrefix("Device:") {
                found = lines[i + 1].replacingOccurrences(of: "Device:", with: "").trimmingCharacters(in: .whitespaces)
                break
            }
        }
        lock.lock(); wifiDeviceCache = (at: now, name: found); lock.unlock()
        return found.isEmpty ? nil : found
    }

    static func parseWiFiName(_ output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("not associated") { return L("未连接 Wi-Fi", "Wi-Fi not connected") }
        if trimmed.contains("is not a Wi-Fi interface") { return "" }
        if let range = trimmed.range(of: "Current Wi-Fi Network:") {
            let ssid = trimmed[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if ssid == "<redacted>" { return L("已连接（macOS 已隐藏名称）", "Connected (redacted by macOS)") }
            if !ssid.isEmpty { return ssid }
        }
        if trimmed.hasPrefix("Error:") { return L("查不到（可能需定位权限）", "Unavailable (location permission may be required)") }
        return L("查不到（可能需定位权限）", "Unavailable (location permission may be required)")
    }

    public static func parseNetstat(_ text: String, iface: String) -> (input: UInt64, output: UInt64)? {
        let rows = text.components(separatedBy: "\n").map { $0.split(whereSeparator: { $0.isWhitespace }).map(String.init) }
        guard let header = rows.first(where: { $0.contains("Ibytes") && $0.contains("Obytes") }),
              let ii = header.firstIndex(of: "Ibytes"), let oi = header.firstIndex(of: "Obytes") else { return nil }
        for row in rows where row.first == iface {
            // macOS 的 utun/lo0 在 `<Link#N>` 后常省略 Address 列，整行少 1 列导致下标左移
            let shift = (row.count == header.count - 1 && row.count > 2 && row[2].hasPrefix("<Link#")) ? 1 : 0
            let iIdx = ii - shift, oIdx = oi - shift
            guard iIdx >= 0, oIdx >= 0, row.count > max(iIdx, oIdx),
                  let input = UInt64(row[iIdx]), let output = UInt64(row[oIdx]) else { continue }
            return (input, output)
        }
        return nil
    }

    static func readInterfaceBytes(iface: String) -> (input: UInt64, output: UInt64)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(first) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let addr = cur {
            cur = addr.pointee.ifa_next
            guard let namePtr = addr.pointee.ifa_name,
                  let sa = addr.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK),
                  let dataPtr = addr.pointee.ifa_data else { continue }
            let name = String(cString: namePtr)
            guard name == iface else { continue }
            let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
            return (UInt64(ifData.ifi_ibytes), UInt64(ifData.ifi_obytes))
        }
        return nil
    }

    static func isGlobalIPv6(_ value: String) -> Bool {
        guard isValidIP(value), value.contains(":"), let first = value.split(separator: ":").first,
              let prefix = UInt16(first, radix: 16) else { return false }
        return prefix & 0xe000 == 0x2000
    }

    private func sampleRate() {
        lock.lock(); let iface = snapshotCache.local.interfaceName; let visible = panelVisible; lock.unlock()
        guard visible, !iface.isEmpty else {
            lock.lock(); snapshotCache.local.downloadBPS = nil; snapshotCache.local.uploadBPS = nil; previousCounters = nil; lock.unlock()
            return
        }
        guard let c = Self.readInterfaceBytes(iface: iface) else {
            lock.lock(); snapshotCache.local.downloadBPS = nil; snapshotCache.local.uploadBPS = nil; previousCounters = nil; lock.unlock()
            return
        }
        let now = Date().timeIntervalSince1970
        lock.lock(); defer { lock.unlock() }
        guard snapshotCache.local.interfaceName == iface else { previousCounters = nil; return }
        if let prev = previousCounters, prev.iface == iface, now - prev.at < 1.5 { return }
        if let prev = previousCounters, prev.iface == iface {
            snapshotCache.local.downloadBPS = rate(prev: prev.input, cur: c.input, dt: now - prev.at)
            snapshotCache.local.uploadBPS = rate(prev: prev.output, cur: c.output, dt: now - prev.at)
        } else {
            snapshotCache.local.downloadBPS = nil; snapshotCache.local.uploadBPS = nil
        }
        previousCounters = (iface, c.input, c.output, now)
    }

    public static func parseDNS(_ text: String) -> [String] {
        var out: [String] = []; var resolver = false
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if resolver && trimmed.hasPrefix("resolver #") { break }
            if trimmed == "resolver #1" { resolver = true; continue }
            let t = line.trimmingCharacters(in: .whitespaces)
            if resolver, t.hasPrefix("nameserver["), let value = t.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces), !value.isEmpty { out.append(String(value)) }
        }
        return Array(NSOrderedSet(array: out)) as? [String] ?? []
    }

    private func tailscaleIP() -> String? {
        for bin in ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"] where FileManager.default.isExecutableFile(atPath: bin) {
            let value = execute(bin, ["ip", "-4"], timeout: 3).trimmingCharacters(in: .whitespacesAndNewlines)
            if isTailscaleIPv4(value) { return value }
        }
        let list = execute("/sbin/ifconfig", [], timeout: 3)
        var current = ""
        for line in list.components(separatedBy: "\n") {
            if !line.hasPrefix("\t") && !line.hasPrefix(" ") { current = line.split(separator: ":").first.map(String.init) ?? "" }
            let t = line.trimmingCharacters(in: .whitespaces)
            if current.hasPrefix("utun"), t.hasPrefix("inet ") {
                let ip = t.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                if isTailscaleIPv4(ip) { return ip }
            }
        }
        return nil
    }

    private func isTailscaleIPv4(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { Int($0) }
        guard isValidIP(ip), p.count == 4, p[0] == 100 else { return false }
        return p[1] >= 64 && p[1] <= 127
    }

    private func probeLeak() -> LeakCheckStatus {
        var leak = LeakCheckStatus()
        let marker = "__VG_STATUS__"
        // 失败时 curl 退出码非 0，也要拿到输出：-w 里带上 http 状态、退出码、错误原因
        let text = execute("/usr/bin/curl", ["-q", "-6", "-s", "-m", "5", "--noproxy", "*", "-w", "\n\(marker)%{http_code} %{exitcode} %{errormsg}\n",
                                             "https://www.cloudflare.com/cdn-cgi/trace"], timeout: 7, allowFailure: true)
        let pieces = text.components(separatedBy: marker)
        let body = pieces.dropLast().joined(separator: marker)
        let status = (pieces.count > 1 ? pieces.last! : "").trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 2).map(String.init)
        let httpStatus = status.first.flatMap { Int($0) } ?? 0
        let curlExit = status.count > 1 ? Int(status[1]) ?? -1 : -1
        let trace = parseTrace(body)
        lock.lock()
        let dns = snapshotCache.local.dnsServers
        let ipv4OK = snapshotCache.aiExits.contains { !$0.isGemini && !$0.ip.isEmpty && $0.error.isEmpty }
        lock.unlock()
        let verdict = ipv6Verdict(traceIP: trace?.ip, httpStatus: httpStatus, curlExit: curlExit,
                                  curlError: status.count > 2 ? status[2] : "", ipv4Reachable: ipv4OK)
        leak.ipv6Blocked = verdict.blocked; leak.ipv6Message = verdict.message
        if let trace, verdict.blocked == false { leak.ipv6Country = trace.loc }
        leak.dnsVerdict = dnsVerdict(dns); leak.checkedAt = Date().timeIntervalSince1970
        return leak
    }

    private func clashBaseURL() -> URL? {
        Self.validatedClashURL(defaults.string(forKey: "clashAPI") ?? "http://127.0.0.1:9090")
    }

    static func validatedClashURL(_ raw: String) -> URL? {
        guard var components = URLComponents(string: raw), let host = components.host?.lowercased(),
              ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host),
              ["http", "https"].contains(components.scheme ?? ""), components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else { return nil }
        if host == "localhost" { components.host = "127.0.0.1" }
        return components.url
    }

    private func jsonRequest(_ base: URL, path: String) throws -> [String: Any] {
        var u = base; u.appendPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        var headers = ["Connection": "close"]
        if let secret = defaults.string(forKey: "clashSecret"), !secret.isEmpty {
            let port = base.port ?? (base.scheme == "https" ? 443 : 80)
            guard ProcessScanner.portOwnedBySelf(port) else { throw ScanError.invalidResponse }
            headers["Authorization"] = "Bearer \(secret)"
        }
        let data = try requestData(u, timeout: 5, headers: headers)
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ScanError.invalidResponse }
        return j
    }

    private func request(_ url: URL, timeout: TimeInterval, headers: [String: String]) throws -> String { String(data: try requestData(url, timeout: timeout, headers: headers), encoding: .utf8) ?? "" }

    private func requestData(_ url: URL, timeout: TimeInterval, headers: [String: String]) throws -> Data {
        var req = URLRequest(url: url); req.timeoutInterval = timeout; req.httpMethod = "GET"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        // 本机控制端口走禁代理单例，避免把 clashSecret 发给系统 HTTP 代理
        let session = Self.validatedClashURL(url.deletingLastPathComponent().absoluteString) != nil ? Self.clashSession : Self.probeSession
        let resultBox = RequestResult()
        let sem = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: req) { data, response, error in
            let value: Result<Data, Error>
            if let error { value = .failure(error) }
            else if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { value = .failure(ScanError.http(http.statusCode)) }
            else { value = .success(data ?? Data()) }
            resultBox.lock.lock(); resultBox.value = value; resultBox.lock.unlock()
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 1) == .timedOut { task.cancel(); throw ScanError.timeout }
        resultBox.lock.lock(); defer { resultBox.lock.unlock() }
        guard let result = resultBox.value else { throw ScanError.invalidResponse }
        return try result.get()
    }

    private enum ScanError: LocalizedError { case timeout, invalidResponse, http(Int); var errorDescription: String? { switch self { case .timeout: return L("请求超时", "Request timed out"); case .invalidResponse: return L("响应格式不正确", "Invalid response"); case .http(let code): return "HTTP \(code)" } } }
    private final class RequestResult {
        let lock = NSLock()
        var value: Result<Data, Error>?
    }
    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate { func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) } }

    private func execute(_ path: String, _ args: [String], timeout: TimeInterval, allowFailure: Bool = false) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path); process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return "" }
        let box = RequestResult()
        let readDone = DispatchSemaphore(value: 0)
        let maxBytes = 2 << 20
        // 限输出 ≤2 MiB 并排空管道，避免子进程输出爆内存或管道满卡死。
        DispatchQueue.global(qos: .utility).async {
            var data = Data()
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                if data.count < maxBytes { data.append(chunk.prefix(maxBytes - data.count)) }
            }
            box.lock.lock(); box.value = .success(data); box.lock.unlock()
            readDone.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            log.warning("只读命令超时：\(path)")
            process.terminate()
            if done.wait(timeout: .now() + 0.2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 0.2)
            }
            try? pipe.fileHandleForReading.close()
            return ""
        }
        guard readDone.wait(timeout: .now() + 1) == .success, allowFailure || process.terminationStatus == 0 else { return "" }
        box.lock.lock(); defer { box.lock.unlock() }
        guard case let .success(data) = box.value else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
