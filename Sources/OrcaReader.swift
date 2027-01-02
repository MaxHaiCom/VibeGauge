import Foundation

// 只读、零凭据 Orca 多账号与额度读取器。
// 严格规则：绝不读取或解密 ~/Library/Application Support/orca/antigravity-accounts/vault 或任何凭据文件。
public enum OrcaReader {
    public struct AntigravityAccount: Equatable {
        public let id: String
        public let label: String
        public let maskedLabel: String
        public let isActive: Bool
        public let authMethod: String
        public var fiveHour: QuotaWindow?
        public var sevenDay: QuotaWindow?
        public var secondaryFiveHour: QuotaWindow?
        public var secondarySevenDay: QuotaWindow?
    }

    public struct CodexReading: Equatable {
        public let planType: String
        public let fiveHour: QuotaWindow?
        public let weekly: QuotaWindow?
        public let updatedAt: TimeInterval
    }

    public struct GrokReading: Equatable {
        public let weekly: QuotaWindow?
        public let updatedAt: TimeInterval
    }

    public struct Snapshot: Equatable {
        public var antigravityAccounts: [AntigravityAccount] = []
        public var codex: CodexReading? = nil
        public var grok: GrokReading? = nil
        public var observedClaudeDirs: [String] = []
        public var fetchedAt: TimeInterval = 0
        public var isEmpty: Bool { antigravityAccounts.isEmpty && codex == nil && grok == nil }
    }

    public static let orcaCLIPath = "/Applications/Orca.app/Contents/Resources/bin/orca"

    public static func orcaSupportDir(home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        "\(home)/Library/Application Support/orca"
    }

    /// 归一化秒 / 毫秒时间戳（`orca account list --json` 输出毫秒，`orca-usage-readings.json` 输出秒）。
    public static func normalizeEpoch(_ raw: Any?) -> TimeInterval? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let v = num.doubleValue
        guard v.isFinite, v > 0 else { return nil }
        return v > 1e12 ? v / 1000.0 : v
    }

    /// 将邮箱转为隐私安全的掩码形式（`ali***@example.com`）。
    public static func maskEmail(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.firstIndex(of: "@") else {
            return trimmed.count <= 3 ? "***" : "\(trimmed.prefix(3))***"
        }
        let local = String(trimmed[..<at])
        let domain = String(trimmed[trimmed.index(after: at)...])
        let keep = local.count <= 3 ? 1 : 3
        return "\(local.prefix(keep))***@\(domain)"
    }

    /// 生成 UI 简洁句柄（local-part）与 CLI/日志脱敏句柄（掩码邮箱），自动对重复项追加 `#uuid4` 区分。
    public static func formatAccountLabels(emails: [(id: String, email: String?)]) -> [String: (label: String, masked: String)] {
        var rawLabels: [String: String] = [:]
        var rawMasked: [String: String] = [:]
        var labelCounts: [String: Int] = [:]
        var maskedCounts: [String: Int] = [:]

        for item in emails {
            let shortID = String(item.id.prefix(4))
            let email = (item.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let label: String
            let masked: String
            if let at = email.firstIndex(of: "@"), !email[..<at].isEmpty {
                label = String(email[..<at])
                masked = maskEmail(email)
            } else {
                label = "Account #\(shortID)"
                masked = "account-#\(shortID)"
            }
            rawLabels[item.id] = label
            rawMasked[item.id] = masked
            labelCounts[label, default: 0] += 1
            maskedCounts[masked, default: 0] += 1
        }

        var result: [String: (label: String, masked: String)] = [:]
        for item in emails {
            let shortID = String(item.id.prefix(4))
            let l0 = rawLabels[item.id] ?? "Account #\(shortID)"
            let m0 = rawMasked[item.id] ?? "account-#\(shortID)"
            let l = (labelCounts[l0] ?? 0) > 1 ? "\(l0) (#\(shortID))" : l0
            let m = (maskedCounts[m0] ?? 0) > 1 ? "\(m0) (#\(shortID))" : m0
            result[item.id] = (l, m)
        }
        return result
    }

    /// 解析 `orca-usage-readings.json`：返回每个 series 键（如 `local|antigravity|<uuid>|gemini-5h`）的最新 `QuotaWindow`。
    public static func parseReadingsFile(_ json: [String: Any]) -> [String: QuotaWindow] {
        guard let series = json["series"] as? [String: Any] else { return [:] }
        var out: [String: QuotaWindow] = [:]
        for (key, rawSeries) in series {
            guard let dict = rawSeries as? [String: Any],
                  let points = dict["points"] as? [[Any]],
                  let last = points.last, last.count >= 2 else { continue }
            guard let captured = normalizeEpoch(last[0]),
                  let pctNum = last[1] as? NSNumber,
                  CFGetTypeID(pctNum) != CFBooleanGetTypeID(),
                  let pct = Fmt.pct(pctNum.doubleValue) else { continue }
            let resetsAt: TimeInterval? = last.count >= 3 ? normalizeEpoch(last[2]) : nil
            let wm = (dict["windowMinutes"] as? NSNumber)?.doubleValue ?? 0
            let winSecs: Double = wm > 0 ? wm * 60.0 : (key.hasSuffix("5h") ? 5 * 3600 : 7 * 86400)
            out[key] = QuotaWindow(usedPct: pct, resetsAt: resetsAt, capturedAt: captured, windowSeconds: winSecs)
        }
        return out
    }

    private static func parseRateWindow(_ dict: Any?, fallbackUpdatedAt: TimeInterval?, defaultSeconds: Double) -> QuotaWindow? {
        guard let d = dict as? [String: Any],
              let usedNum = d["usedPercent"] as? NSNumber,
              CFGetTypeID(usedNum) != CFBooleanGetTypeID(),
              let pct = Fmt.pct(usedNum.doubleValue) else { return nil }
        let wm = (d["windowMinutes"] as? NSNumber)?.doubleValue ?? 0
        let winSecs = wm > 0 ? wm * 60.0 : defaultSeconds
        let resetsAt = normalizeEpoch(d["resetsAt"])
        return QuotaWindow(usedPct: pct, resetsAt: resetsAt, capturedAt: fallbackUpdatedAt, windowSeconds: winSecs)
    }

    private static func newerWindow(_ a: QuotaWindow?, _ b: QuotaWindow?) -> QuotaWindow? {
        switch (a, b) {
        case (nil, nil): return nil
        case (let x?, nil): return x
        case (nil, let y?): return y
        case (let x?, let y?):
            return (y.capturedAt ?? 0) >= (x.capturedAt ?? 0) ? y : x
        }
    }

    /// 合并 `orca account list --json`（可为 nil）与 `orca-usage-readings.json` 序列。
    public static func parseAccountListJSON(_ json: [String: Any]?, readings: [String: QuotaWindow],
                                            observedClaudeDirs: [String] = [], fetchedAt: TimeInterval = Date().timeIntervalSince1970) -> Snapshot {
        var snap = Snapshot(observedClaudeDirs: observedClaudeDirs, fetchedAt: fetchedAt)
        let result = json?["result"] as? [String: Any]
        let ag = result?["antigravity"] as? [String: Any]
        let activeID = (ag?["activeAccountId"] as? String) ?? ""

        // 1. 收集所有账号 ID 与邮箱（CLI accounts + readings 里出现过的 UUID）
        var orderedIDs: [String] = []
        var seenIDs = Set<String>()
        var emailByID: [String: String] = [:]
        var authByID: [String: String] = [:]
        for raw in (ag?["accounts"] as? [[String: Any]] ?? []) {
            guard let id = raw["id"] as? String, !id.isEmpty else { continue }
            if seenIDs.insert(id).inserted { orderedIDs.append(id) }
            if let email = raw["email"] as? String, !email.isEmpty { emailByID[id] = email }
            authByID[id] = (raw["authMethod"] as? String) ?? "consumer"
        }
        // 即使 orca CLI 未运行，也从 readings 恢复全部已记录 UUID（用独立 seenIDs，避免 Swift Optional 置 nil 删除键）
        for key in readings.keys.sorted() where key.hasPrefix("local|antigravity|") {
            let parts = key.split(separator: "|")
            guard parts.count >= 4 else { continue }
            let id = String(parts[2])
            if seenIDs.insert(id).inserted {
                orderedIDs.append(id)
                authByID[id] = "consumer"
            }
        }

        let labelMap = formatAccountLabels(emails: orderedIDs.map { ($0, emailByID[$0]) })
        let rl = result?["rateLimits"] as? [String: Any]
        let agRL = rl?["antigravity"] as? [String: Any]
        let agRLUpdated = normalizeEpoch(agRL?["updatedAt"]) ?? fetchedAt
        let agRLAccountID = ((agRL?["usageMetadata"] as? [String: Any])?["account"] as? [String: Any])?["id"] as? String ?? activeID
        var bucketMap: [String: QuotaWindow] = [:]
        for b in (agRL?["buckets"] as? [[String: Any]] ?? []) {
            guard let bid = b["id"] as? String else { continue }
            let defSec: Double = bid.contains("5h") ? 5 * 3600 : 7 * 86400
            if let w = parseRateWindow(b, fallbackUpdatedAt: agRLUpdated, defaultSeconds: defSec) {
                bucketMap[bid] = w
            }
        }

        var accounts: [AntigravityAccount] = []
        for id in orderedIDs {
            let labels = labelMap[id] ?? ("Account #\(id.prefix(4))", "account-#\(id.prefix(4))")
            let isActive = (!activeID.isEmpty && id == activeID) || (activeID.isEmpty && orderedIDs.count == 1)
            let prefix = "local|antigravity|\(id)|"
            var fh = readings[prefix + "gemini-5h"]
            var sd = readings[prefix + "gemini-weekly"]
            var sf = readings[prefix + "3p-5h"]
            var sw = readings[prefix + "3p-weekly"]
            if !agRLAccountID.isEmpty, id == agRLAccountID {
                fh = newerWindow(fh, bucketMap["gemini-5h"])
                sd = newerWindow(sd, bucketMap["gemini-weekly"])
                sf = newerWindow(sf, bucketMap["3p-5h"])
                sw = newerWindow(sw, bucketMap["3p-weekly"])
            }
            accounts.append(AntigravityAccount(
                id: id,
                label: labels.label,
                maskedLabel: labels.masked,
                isActive: isActive,
                authMethod: authByID[id] ?? "consumer",
                fiveHour: fh,
                sevenDay: sd,
                secondaryFiveHour: sf,
                secondarySevenDay: sw
            ))
        }
        // 排序：当前活跃账号置顶，其余按主池最宽松余量降序，再按 label 升序
        func headroom(_ a: AntigravityAccount) -> Int {
            let wins = [a.fiveHour, a.sevenDay].compactMap { $0 }
            guard !wins.isEmpty else { return -1 }
            return wins.map { max(0, 100 - $0.effectivePct(now: fetchedAt)) }.min() ?? -1
        }
        snap.antigravityAccounts = accounts.sorted {
            if $0.isActive != $1.isActive { return $0.isActive }
            let h0 = headroom($0), h1 = headroom($1)
            if h0 != h1 { return h0 > h1 }
            return $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending
        }

        // 2. Codex 本地额度读数
        let codexRL = rl?["codex"] as? [String: Any]
        let codexUpdated = normalizeEpoch(codexRL?["updatedAt"])
        let codexPlan = (codexRL?["planType"] as? String) ?? ""
        let codex5h = parseRateWindow(codexRL?["session"], fallbackUpdatedAt: codexUpdated, defaultSeconds: 5 * 3600)
        let codexW = newerWindow(
            readings["local|codex|default|weekly"],
            parseRateWindow(codexRL?["weekly"], fallbackUpdatedAt: codexUpdated, defaultSeconds: 7 * 86400)
        )
        if !codexPlan.isEmpty || codex5h != nil || codexW != nil {
            snap.codex = CodexReading(
                planType: codexPlan,
                fiveHour: codex5h,
                weekly: codexW,
                updatedAt: max(codexUpdated ?? 0, codexW?.capturedAt ?? 0, codex5h?.capturedAt ?? 0)
            )
        }

        // 3. Grok 本地额度读数
        let grokRL = rl?["grok"] as? [String: Any]
        let grokUpdated = normalizeEpoch(grokRL?["updatedAt"])
        let grokW = newerWindow(
            readings["local|grok|default|weekly"],
            parseRateWindow(grokRL?["weekly"], fallbackUpdatedAt: grokUpdated, defaultSeconds: 7 * 86400)
        )
        if let grokW {
            snap.grok = GrokReading(weekly: grokW, updatedAt: max(grokUpdated ?? 0, grokW.capturedAt ?? 0))
        }

        return snap
    }
}

extension ProcessScanner {
    /// 只读读取 Orca 的 `claude-observed-config-dirs.json`（仅接受 `home` 下的绝对路径）。
    static func orcaObservedClaudeDirs(home: String) -> [String] {
        let path = "\(OrcaReader.orcaSupportDir(home: home))/claude-observed-config-dirs.json"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        let stdHome = URL(fileURLWithPath: home).standardizedFileURL.path
        return arr.filter { $0.hasPrefix(stdHome + "/") }
    }

    /// 异步或同步刷新 `orca account list --json`（只读零凭据，30s 节流）。
    public func refreshOrcaIfDue(force: Bool = false, sync: Bool = false) {
        let cli = OrcaReader.orcaCLIPath
        guard FileManager.default.isExecutableFile(atPath: cli) else { return }
        // 避免单测临时 home 时误调真实 Orca
        guard home == FileManager.default.homeDirectoryForCurrentUser.path else { return }

        let now = Date().timeIntervalSince1970
        orcaLock.lock()
        let due = force || now - orcaCLICache.at >= 30
        if !due {
            orcaLock.unlock()
            return
        }
        if sync {
            orcaLock.unlock()
            let raw = execBinary(cli, ["account", "list", "--json"], timeout: 5.0)
            let parsed = raw.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let doneAt = Date().timeIntervalSince1970
            orcaLock.lock()
            if let parsed, (parsed["ok"] as? Bool) == true {
                orcaCLICache = (doneAt, parsed)
            } else if orcaCLICache.json == nil {
                orcaCLICache = (doneAt, nil)
            }
            orcaLock.unlock()
            return
        }
        guard !orcaInFlight else {
            orcaLock.unlock()
            return
        }
        orcaInFlight = true
        orcaLock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let raw = self.execBinary(cli, ["account", "list", "--json"], timeout: 4.0)
            let parsed = raw.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let doneAt = Date().timeIntervalSince1970
            self.orcaLock.lock()
            if let parsed, (parsed["ok"] as? Bool) == true {
                self.orcaCLICache = (doneAt, parsed)
            } else {
                self.orcaCLICache = (doneAt, self.orcaCLICache.json)
            }
            self.orcaInFlight = false
            let cb = self.onOrcaUpdated
            self.orcaLock.unlock()
            if parsed != nil { cb?() }
        }
    }

    /// 合并 Orca CLI 缓存与本地 mtime 缓存的 `orca-usage-readings.json`（只读零凭据）。
    func readOrcaSnapshot() -> OrcaReader.Snapshot {
        let supportDir = OrcaReader.orcaSupportDir(home: home)
        let readingsPath = "\(supportDir)/orca-usage-readings.json"
        let readings: [String: QuotaWindow]
        if let json = readJSON(readingsPath) {
            readings = OrcaReader.parseReadingsFile(json)
        } else {
            readings = [:]
        }
        let observed = Self.orcaObservedClaudeDirs(home: home)
        orcaLock.lock()
        let cliJSON = orcaCLICache.json
        let cliAt = orcaCLICache.at
        orcaLock.unlock()
        if cliJSON == nil && readings.isEmpty && observed.isEmpty {
            return OrcaReader.Snapshot()
        }
        return OrcaReader.parseAccountListJSON(
            cliJSON,
            readings: readings,
            observedClaudeDirs: observed,
            fetchedAt: cliAt > 0 ? cliAt : Date().timeIntervalSince1970
        )
    }
}
