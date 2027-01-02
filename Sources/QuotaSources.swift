import Foundation

// 额度来源适配器：Claude / Codex（含远程）/ Grok / Gemini(agy) 各自的额度与档位读取
extension ProcessScanner {
    // MARK: 档位（只报数据里真实有的，查不到就说查不到，不猜）

    /// 自动发现本机全部 Claude Code 配置目录（环境变量 / ~/.config/claude-mac / Orca 观测目录 / ~/.claude），去重保序。
    public static func claudeConfigDirs(home: String, env: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let fm = FileManager.default
        let stdHome = URL(fileURLWithPath: home).standardizedFileURL.path
        var raw: [String] = []
        if home == FileManager.default.homeDirectoryForCurrentUser.path,
           let envDir = env["CLAUDE_CONFIG_DIR"], !envDir.trimmingCharacters(in: .whitespaces).isEmpty {
            raw.append(envDir)
        }
        raw.append("\(home)/.config/claude-mac")
        raw.append(contentsOf: orcaObservedClaudeDirs(home: home))
        raw.append("\(home)/.claude")

        var seen = Set<String>()
        var out: [String] = []
        for path in raw {
            let expanded = (path as NSString).expandingTildeInPath
            let std = URL(fileURLWithPath: expanded).standardizedFileURL.path
            guard std.hasPrefix(stdHome + "/") || std == stdHome else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: std, isDirectory: &isDir), isDir.boolValue else { continue }
            if seen.insert(std).inserted { out.append(std) }
        }
        return out
    }

    /// 跨全部已发现的 Claude 配置目录寻找最新的 `oauthAccount`（含 `~/.claude.json`）。
    func activeClaudeAccountJSON() -> (oauth: [String: Any], sourcePath: String)? {
        let dirs = Self.claudeConfigDirs(home: home, env: env)
        var candidates: [String] = dirs.map { "\($0)/.claude.json" }
        candidates.append("\(home)/.claude.json")
        var seen = Set<String>()
        var best: (oauth: [String: Any], sourcePath: String, score: Double)? = nil
        let fm = FileManager.default
        for p in candidates where seen.insert(p).inserted {
            guard let json = readJSON(p), let oa = json["oauthAccount"] as? [String: Any] else { continue }
            let fetchedMs = (oa["profileFetchedAt"] as? NSNumber)?.doubleValue ?? 0
            let fetchedSec = fetchedMs > 1e12 ? fetchedMs / 1000.0 : fetchedMs
            let mtime = (try? fm.attributesOfItem(atPath: p)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let score = fetchedSec > 0 ? fetchedSec : mtime
            if best == nil || score > best!.score {
                best = (oa, p, score)
            }
        }
        guard let best else { return nil }
        return (best.oauth, best.sourcePath)
    }

    func getClaudeTier() -> String {
        if let oa = activeClaudeAccountJSON()?.oauth {
            let rate = (oa["organizationRateLimitTier"] as? String ?? "").lowercased()   // e.g. default_claude_max_5x
            if rate.contains("max_20x") { return "Max 20x" }
            if rate.contains("max_5x") { return "Max 5x" }
            if rate.contains("max") { return "Max" }
            if rate.contains("enterprise") { return "Enterprise" }
            if rate.contains("team") { return "Team" }
            if rate.contains("pro") { return "Pro" }
            let orgType = (oa["organizationType"] as? String ?? "").lowercased()          // e.g. claude_max / claude_pro
            if orgType.contains("max") { return "Max" }
            if orgType.contains("pro") { return "Pro" }
            if (oa["billingType"] as? String ?? "").contains("subscription") { return L("订阅", "Subscription") }
            return L("已登录", "Signed in")
        }
        if env["ANTHROPIC_API_KEY"] != nil { return "API Key" }
        return L("未登录", "Not signed in")
    }

    /// OpenAI JWT 里的 chatgpt_plan_type → 展示名。没有 "5x" 这种档位，那是 Claude 的叫法。
    public static func codexPlanLabel(_ plan: String) -> String {
        switch plan.lowercased() {
        case "prolite": return "Pro Lite"
        case "pro": return "Pro"
        case "plus": return "Plus"
        case "go": return "Go"
        case "team", "business": return "Team"
        case "enterprise": return "Enterprise"
        case "edu": return "Edu"
        case "free": return "Free"
        case "": return ""
        default: return plan.prefix(1).uppercased() + plan.dropFirst()
        }
    }

    /// 从 `~/.codex/auth.json` 的 `id_token` 读取本机套餐类型兜底（不落盘、不外传、不记录明文）。
    func codexAuthPlanType() -> String {
        guard let auth = readJSON("\(home)/.codex/auth.json"),
              let idTok = (auth["tokens"] as? [String: Any])?["id_token"] as? String else { return "" }
        let segs = idTok.split(separator: ".")
        guard segs.count >= 2 else { return "" }
        var payload = String(segs[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = payload.count % 4
        if rem > 0 { payload += String(repeating: "=", count: 4 - rem) }
        guard let d = Data(base64Encoded: payload),
              let p = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let plan = (p["https://api.openai.com/auth"] as? [String: Any])?["chatgpt_plan_type"] as? String else { return "" }
        return plan
    }

    /// 套餐优先取会话日志里的 plan_type（不碰认证文件）；近两天没会话时才看 auth.json 的 id_token 声明兜底
    func getCodexTier(sessionPlan: String) -> String {
        if !sessionPlan.isEmpty { return ProcessScanner.codexPlanLabel(sessionPlan) }
        let authPlan = codexAuthPlanType()
        if !authPlan.isEmpty { return ProcessScanner.codexPlanLabel(authPlan) }
        if let auth = readJSON("\(home)/.codex/auth.json") {
            let mode = auth["auth_mode"] as? String ?? ""
            if mode == "chatgpt" { return L("ChatGPT 登录", "ChatGPT sign-in") }
            if mode == "api_key" || auth["OPENAI_API_KEY"] != nil { return "API Key" }
        }
        if env["OPENAI_API_KEY"] != nil { return "API Key" }
        return L("未登录", "Not signed in")
    }

    /// Antigravity 本地没有套餐字段；新版 agy 连 token 文件都不落盘了 → 能拉到额度就是登录态
    func getGeminiTier(hasQuota: Bool) -> String {
        if let tok = readJSON("\(home)/.gemini/antigravity-cli/antigravity-oauth-token") {
            let method = (tok["auth_method"] as? String ?? "").lowercased()
            return method == "consumer" ? L("个人 OAuth", "Personal OAuth") : "OAuth"
        }
        if hasQuota { return L("已登录", "Signed in") }
        if env["GEMINI_API_KEY"] != nil { return "API Key" }
        return L("未登录", "Not signed in")
    }

    /// 直接用 grok 自己缓存的 subscription_tier_display（形如 "X Premium+" / "SuperGrok"），原样显示不改写
    func getGrokTier() -> String {
        if let cache = readJSON("\(home)/.grok/settings_cache.json"),
           let payloadStr = cache["payload"] as? String,
           let pData = payloadStr.data(using: .utf8),
           let pJson = try? JSONSerialization.jsonObject(with: pData) as? [String: Any],
           let settings = pJson["settings"] as? [String: Any] {
            if let display = settings["subscription_tier_display"] as? String, !display.isEmpty { return display }
            if let tier = settings["subscription_tier"] as? String, !tier.isEmpty { return tier }
        }
        if let auth = readJSON("\(home)/.grok/auth.json") {
            for v in auth.values {
                if let d = v as? [String: Any], d["auth_mode"] as? String == "oidc" { return L("已登录", "Signed in") }
            }
        }
        if env["XAI_API_KEY"] != nil || env["GROK_API_KEY"] != nil { return "API Key" }
        return L("未登录", "Not signed in")
    }

    // MARK: 额度（全部带 resets_at + 采集时间）

    /// Claude：状态栏截获的 rate_limits（Claude Code 下发的整个对象）+ _captured_at。
    /// 从全部已发现的配置目录与 VibeGauge 桥接文件中取较新的；单窗口自带 captured_at 时优先使用它。
    /// 目前只有 five_hour / seven_day；若将来出现按模型的窗口键（如 seven_day_fable），自动当副池显示，键名即池名。
    func readClaudeQuota() -> (fiveHour: QuotaWindow?, sevenDay: QuotaWindow?, extraName: String, extra5h: QuotaWindow?, extraW: QuotaWindow?, sourcePath: String) {
        var paths = ["\(home)/.config/vibegauge/claude-usage.json"]
        paths.append(contentsOf: Self.claudeConfigDirs(home: home, env: env).map { "\($0)/claude-usage.json" })
        paths.append("\(home)/.claude/claude-usage.json")
        var seen = Set<String>()
        let sources = paths.filter { seen.insert($0).inserted }.compactMap { path -> (path: String, json: [String: Any], at: Double)? in
            guard let json = readJSON(path) else { return nil }
            let mtime = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return (path, json, (json["_captured_at"] as? NSNumber)?.doubleValue ?? mtime)
        }
        guard let newest = sources.max(by: { $0.at < $1.at }) else { return (nil, nil, "", nil, nil, "") }
        let json = newest.json
        let captured: Double? = newest.at
        func win(_ d: Any?, _ windowSeconds: Double) -> QuotaWindow? {
            guard let d = d as? [String: Any], let used = clampPct(d["used_percentage"] as? NSNumber) else { return nil }
            let winCaptured = (d["captured_at"] as? NSNumber)?.doubleValue ?? captured
            return QuotaWindow(usedPct: used, resetsAt: (d["resets_at"] as? NSNumber)?.doubleValue,
                               capturedAt: winCaptured, windowSeconds: windowSeconds)
        }
        var extraName = ""
        var extra5h: QuotaWindow? = nil
        var extraW: QuotaWindow? = nil
        // 只认 five_hour_* / seven_day_* 前缀；目前只展示一个副池，按键名排序取第一个（结果不随字典遍历顺序变）
        for k in json.keys.sorted() where (k.hasPrefix("five_hour_") || k.hasPrefix("seven_day_")) {
            let v = json[k]
            guard let w = win(v, k.hasPrefix("five_hour") ? 5 * 3600 : 7 * 86400) else { continue }
            let base = k.replacingOccurrences(of: "seven_day_", with: "").replacingOccurrences(of: "five_hour_", with: "")
            let name = base.prefix(1).uppercased() + base.dropFirst()
            guard extraName.isEmpty || extraName == name else { continue }   // 只展示一个副池
            extraName = name
            if k.hasPrefix("five_hour") { extra5h = w } else { extraW = w }
        }
        return (win(json["five_hour"], 5 * 3600), win(json["seven_day"], 7 * 86400), extraName, extra5h, extraW, newest.path)
    }

    // MARK: Codex 额度（按 limit_id 分桶：主桶 "codex"，新版 CLI 另报如 codex_bengalfox/Spark；本机 + 远程合并取最新）

    struct CodexBucket {
        var id: String            // limit_id；旧版 CLI 不带 → 视为 "codex"
        var name: String          // limit_name，如 "GPT-5.3-Codex-Spark"
        var fiveHour: QuotaWindow?
        var weekly: QuotaWindow?
        var plan: String
        var captured: TimeInterval
    }
    /// 额度打满：请求被拒时 Codex 写 rate_limits 但百分比全为 null，真信号在 task_complete 的
    /// error.codex_error_info == "usage_limit_exceeded"，重置时刻在 error.message 文案里。
    struct CodexLimitHit {
        var at: TimeInterval
        var resetsAt: TimeInterval?
    }
    struct CodexParse {
        var buckets: [String: CodexBucket] = [:]
        var limitHit: CodexLimitHit? = nil
    }

    /// 另一台真正跑 Codex 的机器（默认空 = 关闭远程合并）。
    /// 开启：`defaults write com.haifeng.vibegauge codexRemoteHost <ssh-host>`，该 host 需能免密 ssh。
    public var codexRemoteHost: String {
        let raw = (UserDefaults.standard.string(forKey: "codexRemoteHost") ?? "").trimmingCharacters(in: .whitespaces)
        return Self.isValidSSHHost(raw) ? raw : ""
    }

    /// 设置页一键开关远程合并（不丢失用户配置的 `codexRemoteHost`）。
    public var codexRemoteMergeEnabled: Bool {
        !UserDefaults.standard.bool(forKey: "codexRemoteMergeDisabled")
    }

    public var effectiveCodexRemoteHost: String {
        codexRemoteMergeEnabled ? codexRemoteHost : ""
    }

    /// 这个值会被拼进 `ssh <host> '...'` 的 shell 命令，所以只放行合法主机名/别名/user@host。
    /// 虽然只有本机用户能写这个 UserDefaults，但拼 shell 就该校验 —— 别给分号和反引号留门。
    public static func isValidSSHHost(_ h: String) -> Bool {
        guard !h.isEmpty, h.count <= 255 else { return false }
        return h.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*(@[A-Za-z0-9][A-Za-z0-9._-]*)?$"#, options: .regularExpression) != nil
    }

    public func codexRemoteStatus() -> (host: String, ok: Bool, ageSeconds: Int?) {
        remoteLock.lock(); defer { remoteLock.unlock() }
        guard remoteCodex.at > 0 else { return (codexRemoteHost, remoteCodex.ok, nil) }
        return (codexRemoteHost, remoteCodex.ok, max(0, Int(Date().timeIntervalSince1970 - remoteCodex.at)))
    }

    func findRateLimits(_ x: Any) -> [String: Any]? {
        guard let d = x as? [String: Any] else { return nil }
        if d["primary"] != nil { return d }
        for v in d.values { if let r = findRateLimits(v) { return r } }
        return nil
    }

    /// 每个 limit_id 取采集时间最新的一条，并抓最新的"额度耗尽"事件。
    /// 不能靠行序：远程输出是多文件拼接、顺序随机；半行/坏行直接跳过。
    func parseCodexText(_ text: String, fallbackTime: TimeInterval) -> CodexParse {
        var out = CodexParse()
        for l in text.components(separatedBy: "\n") {
            let hasPct = l.contains("used_percent")
            let hasHit = l.contains("usage_limit_exceeded")
            guard hasPct || hasHit,
                  let data = l.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let ts = parseISO(json["timestamp"] as? String) ?? fallbackTime

            if hasHit, let msg = findErrorMessage(json) {
                if ts > (out.limitHit?.at ?? -1) {
                    out.limitHit = CodexLimitHit(at: ts, resetsAt: Fmt.parseUsageLimitReset(msg))
                }
            }

            guard hasPct, let rl = findRateLimits(json) else { continue }
            let rawId = rl["limit_id"] as? String ?? ""
            let id = rawId.isEmpty ? "codex" : rawId
            if ts <= (out.buckets[id]?.captured ?? -1) { continue }
            var b = CodexBucket(id: id, name: rl["limit_name"] as? String ?? "", fiveHour: nil, weekly: nil,
                                plan: rl["plan_type"] as? String ?? "", captured: ts)
            for key in ["primary", "secondary"] {
                guard let w = rl[key] as? [String: Any], let used = clampPct(w["used_percent"] as? NSNumber) else { continue }
                let mins = (w["window_minutes"] as? NSNumber)?.intValue ?? 0
                let isWeekly = mins > 0 ? mins >= 1440 : (key == "secondary")
                let win = QuotaWindow(usedPct: used, resetsAt: (w["resets_at"] as? NSNumber)?.doubleValue, capturedAt: ts,
                                      windowSeconds: mins > 0 ? Double(mins) * 60 : (isWeekly ? 7 * 86400 : 5 * 3600))
                if isWeekly { b.weekly = win } else { b.fiveHour = win }
            }
            // 百分比全 null（请求被拒时就是这样）→ 不是有效快照，别覆盖旧的真值
            if b.fiveHour != nil || b.weekly != nil { out.buckets[id] = b }
        }
        return out
    }

    func findErrorMessage(_ x: Any) -> String? {
        guard let d = x as? [String: Any] else { return nil }
        if let e = d["error"] as? [String: Any] {
            if (e["codex_error_info"] as? String) == "usage_limit_exceeded", let m = e["message"] as? String { return m }
        }
        for v in d.values { if let r = findErrorMessage(v) { return r } }
        return nil
    }

    static func mergeNewestStatic(_ into: inout CodexParse, _ src: CodexParse) {
        for (id, b) in src.buckets where b.captured > (into.buckets[id]?.captured ?? -1) { into.buckets[id] = b }
        if let h = src.limitHit, h.at > (into.limitHit?.at ?? -1) { into.limitHit = h }
    }

    func mergeNewest(_ into: inout CodexParse, _ src: CodexParse) {
        Self.mergeNewestStatic(&into, src)
    }

    /// ~/.codex/sessions 下 window 秒内改过的会话文件（修改时间每次实时读）。
    /// 按修改时间找、不按目录日期：`codex resume` 的旧会话会继续写进它创建那天的目录，只看最近几天的目录就漏了。
    /// 候选集（7 天内改过的）60 秒刷新一次 —— 目录里常有上千个文件，不能每 8 秒全量遍历。
    func codexSessionFiles(modifiedWithin window: TimeInterval) -> [(path: String, mtime: TimeInterval)] {
        let fm = FileManager.default
        let now = Date().timeIntervalSince1970
        if now - codexCandidates.at >= 60 {
            var paths: [String] = []
            let root = URL(fileURLWithPath: "\(home)/.codex/sessions")
            if let en = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
                for case let url as URL in en where url.pathExtension == "jsonl" {
                    if let d = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                       now - d.timeIntervalSince1970 < 7 * 86400 { paths.append(url.path) }
                }
            }
            codexCandidates = (now, paths)
        }
        return codexCandidates.paths.compactMap { path in
            guard let d = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                  now - d.timeIntervalSince1970 < window else { return nil }
            return (path, d.timeIntervalSince1970)
        }
    }

    /// 本机：48h 内改过的会话文件，各取每桶最新；单文件按 mtime 缓存
    func readLocalCodex() -> CodexParse {
        let files = codexSessionFiles(modifiedWithin: 48 * 3600)
        var merged = CodexParse()
        var seen = Set<String>()
        for f in files {
            seen.insert(f.path)
            let parsed: CodexParse
            if let c = codexFileCache[f.path], c.mtime == f.mtime {
                parsed = c.parsed
            } else {
                // 额度行每个请求都写一次，正常在末尾 256 KB 里；没有就逐级往前多读，32 MB 封顶 ——
                // 那么久没写过额度的会话早就不活跃了，别的文件里有更新的值。绝不整个读进内存。
                var window = 256 * 1024
                var tail = readTail(f.path, maxBytes: window)
                var pr = parseCodexText(tail, fallbackTime: f.mtime)
                while pr.buckets.isEmpty, pr.limitHit == nil, tail.utf8.count >= window, window < 32 << 20 {
                    window = min(window * 4, 32 << 20)
                    tail = readTail(f.path, maxBytes: window)
                    pr = parseCodexText(tail, fallbackTime: f.mtime)
                }
                parsed = pr
                codexFileCache[f.path] = (f.mtime, pr)
            }
            mergeNewest(&merged, parsed)
        }
        codexFileCache = codexFileCache.filter { seen.contains($0.key) }
        return merged
    }

    /// 远程主机（`codexRemoteHost`，默认关闭）：后台异步 ssh 拉 48h 内会话文件各自最后一条额度行。
    /// 60s 节流 + in-flight 防重入；失败保留上次结果；绝不阻塞扫描或主线程。
    public func refreshRemoteCodexIfDue(force: Bool = false) {
        let host = effectiveCodexRemoteHost
        guard !host.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        remoteLock.lock()
        let due = force || now - remoteCodex.at >= 60
        guard due, !remoteInFlight else { remoteLock.unlock(); return }
        remoteInFlight = true
        remoteLock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            defer {
                self.remoteLock.lock()
                self.remoteInFlight = false
                self.remoteLock.unlock()
            }
            // 每个文件取：最后一条含百分比的行 + 最后一条额度耗尽事件
            let script = #"for f in $(find ~/.codex/sessions -name "*.jsonl" -mmin -2880 2>/dev/null); do tail -c 262144 "$f" | grep used_percent | tail -1; tail -c 262144 "$f" | grep usage_limit_exceeded | tail -1; done; echo __OK__"#
            let out = self.execBinary("/usr/bin/ssh", ["-o", "BatchMode=yes", "-o", "ConnectTimeout=4", "-o", "ServerAliveInterval=5", "--", host, script], timeout: 12)
            let ok = out.contains("__OK__")
            let doneAt = Date().timeIntervalSince1970
            let parsed = ok ? self.parseCodexText(out, fallbackTime: doneAt) : CodexParse()
            self.remoteLock.lock()
            self.remoteCodex = ok ? (doneAt, true, parsed) : (doneAt, false, self.remoteCodex.parsed)
            self.remoteLock.unlock()
            self.log.notice("remote codex \(host) ok=\(ok) buckets=\(parsed.buckets.count) limitHit=\(parsed.limitHit != nil)")
        }
    }

    struct CodexSnapshot {
        var primary: CodexBucket?
        var buckets: [String: CodexBucket]
        var plan: String
        var remoteOK: Bool
        var remoteMismatch: Bool = false
        var remotePlan: String = ""
        var remotePrimary: CodexBucket? = nil
        var usedOrca: Bool = false
    }

    /// 纯合并逻辑（离线可测）：保护本机账号不被远程不同套餐（如远程主机 Team 覆盖本机 Pro Lite）覆盖。
    static func mergeCodex(local: CodexParse, localFallbackPlan: String, orca: OrcaReader.CodexReading?,
                           remote: CodexParse, remoteEnabled: Bool, remoteOK: Bool, now: TimeInterval) -> CodexSnapshot {
        var merged = local
        let localSessionPlan = local.buckets.values.sorted { $0.captured > $1.captured }.first { !$0.plan.isEmpty }?.plan ?? ""
        let localPlan = !localSessionPlan.isEmpty ? localSessionPlan
            : (!(orca?.planType ?? "").isEmpty ? (orca?.planType ?? "") : localFallbackPlan)

        var usedOrca = false
        if let orca {
            let orcaPlanOK = orca.planType.isEmpty || localPlan.isEmpty || orca.planType.lowercased() == localPlan.lowercased()
            if orcaPlanOK {
                let existing = merged.buckets["codex"]
                var b = existing ?? CodexBucket(id: "codex", name: "", fiveHour: nil, weekly: nil,
                                                plan: !orca.planType.isEmpty ? orca.planType : localPlan, captured: orca.updatedAt)
                if let ow = orca.weekly, (ow.capturedAt ?? 0) > (b.weekly?.capturedAt ?? -1) {
                    b.weekly = ow
                    b.captured = max(b.captured, ow.capturedAt ?? 0)
                    usedOrca = true
                }
                if let ofh = orca.fiveHour, (ofh.capturedAt ?? 0) > (b.fiveHour?.capturedAt ?? -1) {
                    b.fiveHour = ofh
                    b.captured = max(b.captured, ofh.capturedAt ?? 0)
                    usedOrca = true
                }
                if usedOrca {
                    if b.plan.isEmpty { b.plan = !orca.planType.isEmpty ? orca.planType : localPlan }
                    merged.buckets["codex"] = b
                }
            }
        }

        let remotePlan = remote.buckets.values.sorted { $0.captured > $1.captured }.first { !$0.plan.isEmpty }?.plan ?? ""
        var remoteMismatch = false
        var remotePrimary: CodexBucket? = nil
        if remoteEnabled {
            if !localPlan.isEmpty && !remotePlan.isEmpty && localPlan.lowercased() != remotePlan.lowercased() {
                remoteMismatch = true
                remotePrimary = remote.buckets["codex"]
            } else {
                mergeNewestStatic(&merged, remote)
            }
        }

        let plan = !remoteMismatch
            ? (merged.buckets.values.sorted { $0.captured > $1.captured }.first { !$0.plan.isEmpty }?.plan ?? localPlan)
            : localPlan
        var primary = merged.buckets["codex"]

        // 额度耗尽事件比最后一个百分比快照更新 → 真值就是 100%，重置时刻取错误文案里的时间
        if let hit = merged.limitHit, hit.at > (primary?.weekly?.capturedAt ?? -1) {
            let stillHit = (hit.resetsAt ?? .greatestFiniteMagnitude) > now
            if stillHit {
                let win = QuotaWindow(usedPct: 100, resetsAt: hit.resetsAt ?? primary?.weekly?.resetsAt, capturedAt: hit.at,
                                      windowSeconds: 7 * 86400)
                if primary == nil {
                    primary = CodexBucket(id: "codex", name: "", fiveHour: nil, weekly: win, plan: plan, captured: hit.at)
                } else {
                    primary?.weekly = win
                    primary?.captured = hit.at
                }
            }
        }
        return CodexSnapshot(primary: primary, buckets: merged.buckets, plan: plan, remoteOK: remoteOK,
                             remoteMismatch: remoteMismatch, remotePlan: remotePlan, remotePrimary: remotePrimary, usedOrca: usedOrca)
    }

    /// 只展示主桶 "codex"；其余桶通过 `buckets` 返回给详情页，避免重复解析本机日志
    func codexSnapshot() -> CodexSnapshot {
        let local = readLocalCodex()
        let orcaCodex = readOrcaSnapshot().codex
        remoteLock.lock()
        let remote = remoteCodex
        remoteLock.unlock()
        return Self.mergeCodex(
            local: local,
            localFallbackPlan: codexAuthPlanType(),
            orca: orcaCodex,
            remote: remote.parsed,
            remoteEnabled: !effectiveCodexRemoteHost.isEmpty,
            remoteOK: remote.ok,
            now: Date().timeIntervalSince1970
        )
    }

    /// Grok：grok CLI 自己在 ~/.grok/logs/unified.jsonl 记 "billing: fetched credits config"
    /// （creditUsagePercent = 周额度已用 %，currentPeriod.end = 重置点，subscriptionTier）。文件按 mtime+size 缓存，上限 16 MB。
    /// 若 Orca 有更新鲜的 grok 周额度则补全/覆盖。
    func readGrokQuota() -> (weekly: QuotaWindow?, tier: String) {
        let path = "\(home)/.grok/logs/unified.jsonl"
        var localWeekly: QuotaWindow? = nil
        var tier = ""
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let mod = attrs[.modificationDate] as? Date {
            let mtime = mod.timeIntervalSince1970
            let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            if let c = grokQuotaCache, c.mtime == mtime, c.size == size {
                localWeekly = c.weekly
                tier = c.tier
            } else {
                outer: for maxBytes in [512 * 1024, 4 << 20, 16 << 20] {
                    let text = readTail(path, maxBytes: maxBytes)
                    for l in text.components(separatedBy: "\n").reversed() where l.contains("fetched credits config") {
                        guard let data = l.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let ctx = json["ctx"] as? [String: Any],
                              let cfg = ctx["config"] as? [String: Any],
                              let pct = clampPct(cfg["creditUsagePercent"] as? NSNumber) else { continue }
                        let period = cfg["currentPeriod"] as? [String: Any]
                        let pStart = parseISO(period?["start"] as? String)
                        let pEnd = parseISO(period?["end"] as? String)
                        localWeekly = QuotaWindow(usedPct: pct, resetsAt: pEnd, capturedAt: parseISO(json["ts"] as? String),
                                                  windowSeconds: (pStart != nil && pEnd != nil) ? max(0, pEnd! - pStart!) : 0)
                        tier = ctx["subscriptionTier"] as? String ?? ""
                        break outer
                    }
                    if text.utf8.count < maxBytes { break }
                }
                grokQuotaCache = (mtime, size, localWeekly, tier)
            }
        }
        if let orcaW = readOrcaSnapshot().grok?.weekly {
            if let lw = localWeekly {
                if (orcaW.capturedAt ?? 0) > (lw.capturedAt ?? 0) {
                    localWeekly = orcaW
                }
            } else {
                localWeekly = orcaW
            }
        }
        return (localWeekly, tier)
    }

    /// Gemini（Antigravity）：两个池 gemini / 3p，各有 5h 与周窗口。
    /// 主来源为 VibeGauge 自带桥接 ~/.config/vibegauge/agy-quota.json；
    /// 装了 agy-hud 的 ~/.cache/agy-hud/quota_cache.json 仅作缺失 / 过期或明显更新（>10s）时的兜底，避免同次写入竞态反压主源。
    /// Kimi Code 用量：官方本机服务 `kimi web` 的 GET /api/v1/oauth/usage（token 在 ~/.kimi-code/server.token，
    /// 只发往 127.0.0.1）。没开 kimi web 就读不到 —— 如实说，不猜。
    func readKimiQuota() -> (fiveHour: QuotaWindow?, week: QuotaWindow?, month: QuotaWindow?, tier: String, note: String, extra: String) {
        let base = "\(home)/.kimi-code"
        guard let token = (try? String(contentsOfFile: "\(base)/server.token", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return (nil, nil, nil, L("已安装", "Installed"), L("运行一次 kimi web 后可读取官方额度", "Run kimi web once to read the official quota"), "")
        }
        // 实例登记文件格式官方没写：只从里面认端口（数字 port 或 url 里的端口），再加上默认 58627 起几个
        var ports: [Int] = []
        for f in (try? FileManager.default.contentsOfDirectory(atPath: "\(base)/server/instances")) ?? [] {
            guard let j = readJSON("\(base)/server/instances/\(f)") else { continue }
            if let p = (j["port"] as? NSNumber)?.intValue { ports.append(p) }
            else if let u = (j["url"] as? String).flatMap(URLComponents.init(string:))?.port { ports.append(u) }
        }
        ports += [58627, 58628, 58629]
        var seen = Set<Int>()
        let now = Date().timeIntervalSince1970
        kimiPortCache = kimiPortCache.filter { now - $0.value.at < 30 }
        for port in ports where (1024...65535).contains(port) && seen.insert(port).inserted {
            let owned: Bool
            if let c = kimiPortCache[port], now - c.at < 5 {
                owned = c.owned
            } else {
                owned = Self.portOwnedBySelf(port)
                kimiPortCache[port] = (now, owned)
            }
            // token 能访问 kimi web 的全部接口：端口得是自己账号的进程在监听（别的账号抢占端口冒充就拿不到 token），
            // 再用免鉴权的 healthz 确认是 kimi web（响应信封带 request_id），才发 token
            guard owned, let health = probeLocalJSON("http://127.0.0.1:\(port)/api/v1/healthz") as? [String: Any], health["request_id"] != nil,
                  let json = probeLocalJSON("http://127.0.0.1:\(port)/api/v1/oauth/usage", headers: ["Authorization": "Bearer \(token)"]) else { continue }
            let r = Self.parseKimiUsage(json, capturedAt: now)
            return (r.fiveHour, r.week, r.month, "Kimi Code", r.error ?? "", r.extra)
        }
        return (nil, nil, nil, L("已登录", "Signed in"), L("kimi web 没在运行，读不到官方额度", "kimi web is not running; official quota unavailable"), "")
    }

    /// 响应信封 {code, data:{kind:"ok", quota:{usages:{limit5h|limit7d|monthTotal|monthCode:{usedRatio 0–1, resetAt RFC3339}}, extraUsage}}}
    /// 或 data.kind == "error"。usages 按实际下发的条目渲染（新会员没有 limit7d）。
    static func parseKimiUsage(_ json: Any, capturedAt: TimeInterval)
        -> (fiveHour: QuotaWindow?, week: QuotaWindow?, month: QuotaWindow?, error: String?, extra: String) {
        guard let env = json as? [String: Any], let data = env["data"] as? [String: Any] else { return (nil, nil, nil, L("响应格式无法识别", "Unrecognized response"), "") }
        if data["kind"] as? String != "ok" || ((env["code"] as? NSNumber)?.intValue ?? 0) != 0 {
            return (nil, nil, nil, L("Kimi 账号服务报错：", "Kimi account service error: ") + String((data["message"] as? String ?? "").prefix(80)), "")
        }
        let quota = data["quota"] as? [String: Any] ?? [:]
        var usages: [String: [String: Any]] = [:]
        if let d = quota["usages"] as? [String: Any] {
            for (k, v) in d { if let e = v as? [String: Any] { usages[k] = e } }
        } else if let a = quota["usages"] as? [[String: Any]] {           // 万一是数组形态：按 name / window 字段归位
            for e in a { if let k = (e["name"] ?? e["window"]) as? String { usages[k] = e } }
        }
        func win(_ key: String, _ seconds: Double) -> QuotaWindow? {
            guard let e = usages[key], let r = (e["usedRatio"] as? NSNumber)?.doubleValue, let pct = Fmt.pct(max(-1, min(2, r)) * 100) else { return nil }
            return QuotaWindow(usedPct: pct, resetsAt: Fmt.parseISODate(e["resetAt"] as? String),
                               capturedAt: capturedAt, windowSeconds: seconds)
        }
        var extra = ""
        if let x = quota["extraUsage"] as? [String: Any], let bal = (x["balanceCents"] as? NSNumber)?.doubleValue {
            extra = L("加油包余额 ", "Extra usage balance ") + String(format: "%.2f %@", bal / 100, (x["currency"] as? String) ?? "")
        }
        // 月额度与 Kimi 会员共享，打满会冻结 Kimi Code：主条显示总额度，Code 自己的月用量另算不重复画
        return (win("limit5h", 5 * 3600), win("limit7d", 7 * 86400), win("monthTotal", 30 * 86400) ?? win("monthCode", 30 * 86400), nil, extra)
    }

    func readGeminiQuota() -> (native5h: QuotaWindow?, nativeW: QuotaWindow?, tp5h: QuotaWindow?, tpW: QuotaWindow?) {
        let r = readAntigravityQuotaWithAccounts()
        return (r.native5h, r.nativeW, r.tp5h, r.tpW)
    }

    /// 选择 Antigravity 主来源（agy-quota.json）与兜底来源（agy-hud quota_cache.json）：
    /// 仅当主源缺失、主源已过期而兜底未过期、或兜底未过期且明显更新（>10s）时才采用兜底。
    static func pickAntigravityWindow(primary: QuotaWindow?, fallback: QuotaWindow?, now: TimeInterval) -> QuotaWindow? {
        guard let p = primary else { return fallback }
        guard let f = fallback else { return p }
        let primaryExpired = p.resetsAt.map { $0 <= now } ?? false
        let fallbackExpired = f.resetsAt.map { $0 <= now } ?? false
        if !fallbackExpired && (primaryExpired || (f.capturedAt ?? 0) > (p.capturedAt ?? 0) + 10.0) {
            return f
        }
        return p
    }

    /// 合并本地桥接窗口与 Orca 活跃账号窗口：已过期窗口即便 capturedAt 更新也不覆盖未过期的活跃窗口。
    static func mergeAntigravityWindow(_ a: QuotaWindow?, _ b: QuotaWindow?, now: TimeInterval) -> QuotaWindow? {
        switch (a, b) {
        case (nil, nil): return nil
        case (let x?, nil): return x
        case (nil, let y?): return y
        case (let x?, let y?):
            let xExpired = x.resetsAt.map { $0 <= now } ?? false
            let yExpired = y.resetsAt.map { $0 <= now } ?? false
            let xHasFuture = x.resetsAt.map { $0 > now } ?? false
            let yHasFuture = y.resetsAt.map { $0 > now } ?? false
            if xExpired && !yExpired && yHasFuture { return y }
            if yExpired && !xExpired && xHasFuture { return x }
            return (y.capturedAt ?? 0) > (x.capturedAt ?? 0) ? y : x
        }
    }

    /// 合并单会话状态栏额度（主源 agy-quota.json，兜底 agy-hud）与 Orca 多账号额度；无 Orca 时无缝回退单会话文件。
    func readAntigravityQuotaWithAccounts() -> (native5h: QuotaWindow?, nativeW: QuotaWindow?, tp5h: QuotaWindow?, tpW: QuotaWindow?, accounts: [AccountQuota], activeLabel: String) {
        let now = Date().timeIntervalSince1970
        let primaryJSON = readJSON("\(home)/.config/vibegauge/agy-quota.json")
        let fallbackJSON = readJSON("\(home)/.cache/agy-hud/quota_cache.json")
        func parseWin(_ json: [String: Any]?, _ poolName: String, _ key: String) -> QuotaWindow? {
            guard let json,
                  let pools = json["pools"] as? [String: Any], let p = pools[poolName] as? [String: Any],
                  let w = p[key] as? [String: Any], let rf = (w["remaining_fraction"] as? NSNumber)?.doubleValue,
                  let pct = Fmt.pct((1.0 - rf) * 100.0) else { return nil }
            return QuotaWindow(
                usedPct: pct,
                resetsAt: (w["reset_at"] as? NSNumber)?.doubleValue,
                capturedAt: (w["recorded_at"] as? NSNumber)?.doubleValue ?? (json["updated_at"] as? NSNumber)?.doubleValue,
                windowSeconds: key == "5h" ? 5 * 3600 : 7 * 86400
            )
        }
        func win(_ poolName: String, _ key: String) -> QuotaWindow? {
            Self.pickAntigravityWindow(
                primary: parseWin(primaryJSON, poolName, key),
                fallback: parseWin(fallbackJSON, poolName, key),
                now: now
            )
        }

        var n5 = win("gemini", "5h")
        var nw = win("gemini", "weekly")
        var t5 = win("3p", "5h")
        var tw = win("3p", "weekly")

        let orcaAccounts = readOrcaSnapshot().antigravityAccounts
        var accounts: [AccountQuota] = orcaAccounts.map { a in
            AccountQuota(
                id: a.id,
                label: a.label,
                maskedLabel: a.maskedLabel,
                isActive: a.isActive,
                authMethod: a.authMethod,
                fiveHour: a.fiveHour,
                sevenDay: a.sevenDay,
                secondaryFiveHour: a.secondaryFiveHour,
                secondarySevenDay: a.secondarySevenDay,
                source: "Orca"
            )
        }
        var activeLabel = ""
        if let idx = accounts.firstIndex(where: \.isActive) {
            activeLabel = accounts[idx].label
            n5 = Self.mergeAntigravityWindow(n5, accounts[idx].fiveHour, now: now)
            nw = Self.mergeAntigravityWindow(nw, accounts[idx].sevenDay, now: now)
            t5 = Self.mergeAntigravityWindow(t5, accounts[idx].secondaryFiveHour, now: now)
            tw = Self.mergeAntigravityWindow(tw, accounts[idx].secondarySevenDay, now: now)
            accounts[idx].fiveHour = n5
            accounts[idx].sevenDay = nw
            accounts[idx].secondaryFiveHour = t5
            accounts[idx].secondarySevenDay = tw
        }
        return (n5, nw, t5, tw, accounts, activeLabel)
    }
}
