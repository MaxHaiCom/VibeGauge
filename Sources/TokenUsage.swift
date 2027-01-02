import Foundation

// Token 遥测：Claude 会话增量解析（requestId 去重）、按项目归因、各 CLI 今日用量
extension ProcessScanner {
    func sessionCwd(of path: String) -> String? {
        if let c = fileCwdCache[path] { return c.isEmpty ? nil : c }
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        // Codex 首行 session_meta 常含长系统提示词（可能 >16 KB），先读 256 KB
        let head = String(decoding: (try? fh.read(upToCount: 262_144)) ?? Data(), as: UTF8.self)
        var found = ""
        for line in head.split(separator: "\n").prefix(20) {
            guard line.contains("\"cwd\""),
                  let data = line.data(using: .utf8),
                  let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let c = j["cwd"] as? String, !c.isEmpty { found = c; break }
            if let p = j["payload"] as? [String: Any], let c = p["cwd"] as? String, !c.isEmpty { found = c; break }
        }
        if fileCwdCache.count >= 256 { fileCwdCache.removeAll(keepingCapacity: true) }
        fileCwdCache[path] = found
        return found.isEmpty ? nil : found
    }
    // MARK: Token 遥测（增量解析，requestId 去重）

    func parseAssistantLine(_ line: Substring) -> InteractionRecord? { parseAssistantLine(Data(line.utf8)) }

    static let assistantMarker = Data("\"type\":\"assistant\"".utf8)
    static let apiErrorMarkers = [Data("\"isApiErrorMessage\":true".utf8), Data("\"subtype\":\"api_error\"".utf8)]

    /// Claude Code 日志里的错误事件 → (uuid, 时间, 是否最终失败, 类型)。
    /// 最终失败 = CLI 合成的错误回复（isApiErrorMessage，模型 <synthetic>）；重试 = system/api_error（带 retryAttempt）。
    static func claudeAnomaly(_ data: Data) -> (id: String, ts: TimeInterval, final: Bool, kind: RequestAnomalies.Kind)? {
        guard apiErrorMarkers.contains(where: { data.range(of: $0) != nil }),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = j["uuid"] as? String, let ts = Fmt.parseISODate(j["timestamp"] as? String) else { return nil }
        if j["isApiErrorMessage"] as? Bool == true {
            let status = (j["apiErrorStatus"] as? NSNumber)?.intValue ?? 0
            let err = (j["error"] as? String ?? "").lowercased()
            let kind: RequestAnomalies.Kind =
                status == 429 || err.contains("rate") ? .rateLimit :
                status == 529 || err.contains("overload") ? .overloaded :
                status == 401 || status == 403 || err.contains("auth") ? .auth :
                status >= 500 || err.contains("server") ? .server : .other
            return (id, ts, true, kind)
        }
        guard j["type"] as? String == "system", j["subtype"] as? String == "api_error" else { return nil }
        let e = j["error"] as? [String: Any] ?? [:]
        let status = (e["status"] as? NSNumber)?.intValue ?? 0
        // 先看明确的状态码；rateLimits 字段只是附带的额度信息，出现了不代表这次是被限流
        let kind: RequestAnomalies.Kind =
            status == 429 ? .rateLimit :
            status == 529 ? .overloaded :
            status == 401 || status == 403 ? .auth :
            status >= 500 ? .server :
            (e["connection"] as? [String: Any])?["code"] != nil || e["isNetworkDown"] as? Bool == true ? .connection : .other
        return (id, ts, false, kind)
    }
    static let usageMarker = Data("\"usage\":".utf8)
    /// 先在字节层筛：绝大多数行是工具输出和正文，不做 JSON 解码
    func parseAssistantLine(_ data: Data) -> InteractionRecord? {
        guard data.range(of: Self.usageMarker) != nil, data.range(of: Self.assistantMarker) != nil,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = json["message"] as? [String: Any],
              let usage = msg["usage"] as? [String: Any] else { return nil }
        let model = msg["model"] as? String ?? ""
        if model.contains("synthetic") { return nil }
        let id = (json["requestId"] as? String) ?? (msg["id"] as? String) ?? (json["uuid"] as? String) ?? UUID().uuidString
        let inp = usage["input_tokens"] as? Int ?? 0
        let cRead = usage["cache_read_input_tokens"] as? Int ?? 0
        let cCreate = usage["cache_creation_input_tokens"] as? Int ?? 0
        let out = usage["output_tokens"] as? Int ?? 0
        let thinking = (usage["output_tokens_details"] as? [String: Any])?["thinking_tokens"] as? Int ?? 0
        return InteractionRecord(
            id: id, model: model, timestamp: parseISO(json["timestamp"] as? String) ?? 0,
            contextTokens: inp + cRead + cCreate, cacheReadTokens: cRead, outputTokens: out, thinkingTokens: thinking
        )
    }

    /// jsonl 是 append-only：只解析上次 offset 之后新增的完整行；文件变小则整体重解析
    func refreshFileState(path: String, mtime: TimeInterval, size: UInt64) -> FileParseState {
        var state = fileStates[path] ?? FileParseState()
        if state.mtime == mtime && state.size == size { return state }

        guard let fh = FileHandle(forReadingAtPath: path) else { return state }
        defer { try? fh.close() }
        // 变小、或前 256 字节指纹变了 = 被截断重写 / 替换 → 整体重解析（正常 append 两者都不变）
        let head = (try? fh.read(upToCount: 256)) ?? Data()
        if size < state.size || head != state.head { state = FileParseState() }
        state.head = head
        var turns = state.turns
        var anomalies = state.anomalies
        var compactions = state.compactions
        do {
            state.parsedOffset = try LineReader.read(fh, from: state.parsedOffset, to: size) { line, _ in
                if var rec = parseAssistantLine(line) {
                    if rec.timestamp == 0 { rec.timestamp = mtime }
                    turns[rec.id] = rec   // 同 requestId 后写覆盖前写（usage 相同）
                } else if let a = Self.claudeAnomaly(line) {
                    anomalies[a.id] = (a.ts, a.final, a.kind)
                } else if let c = Self.claudeCompaction(line) {
                    compactions[c.id] = c.event
                }
            }
        } catch { return state }
        state.turns = turns
        state.anomalies = anomalies
        state.compactions = compactions
        state.mtime = mtime
        state.size = size
        fileStates[path] = state
        return state
    }

    public func scanTokens() -> TokenStats {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        let fm = FileManager.default
        let projectRoots = Self.claudeConfigDirs(home: home, env: env)
            .map { "\($0)/projects" }
            .filter { fm.fileExists(atPath: $0) }
        guard !projectRoots.isEmpty else {
            // 没装 Claude Code：Claude 这边没东西，但只用 Codex 的人照样要看到按项目归因
            fileStates = [:]
            var s = TokenStats()
            var byProject: [String: ProjectUsage] = [:]
            mergeCodexProjects(into: &byProject, startOfToday: Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
            s.todayByProject = byProject.values.sorted { $0.ctx > $1.ctx }
            return s
        }

        let horizon = now - 24.0 * 3600.0
        var seen = Set<String>()
        var byId: [String: InteractionRecord] = [:]   // 跨文件及跨配置目录再去重（--fork-session 会把历史复制进新文件）
        var anomalyById: [String: (ts: TimeInterval, final: Bool, kind: RequestAnomalies.Kind)] = [:]   // 同理按 uuid 去重
        var idPath: [String: String] = [:]            // 这轮最终算在哪个文件上 → 用来归因到项目目录
        for projectsDir in projectRoots {
            guard let en = fm.enumerator(atPath: projectsDir) else { continue }
            while let el = en.nextObject() as? String {
                guard el.hasSuffix(".jsonl") else { continue }
                let path = "\(projectsDir)/\(el)"
                guard seen.insert(path).inserted,
                      let attrs = try? fm.attributesOfItem(atPath: path),
                      let mod = attrs[.modificationDate] as? Date else { continue }
                let mtime = mod.timeIntervalSince1970
                guard mtime > horizon else { continue }
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                let st = refreshFileState(path: path, mtime: mtime, size: size)
                for (id, rec) in st.turns {
                    if let old = byId[id], old.timestamp >= rec.timestamp { continue }
                    byId[id] = rec
                    idPath[id] = path
                }
                for (id, a) in st.anomalies { anomalyById[id] = a }
            }
        }
        fileStates = fileStates.filter { seen.contains($0.key) }
        let all = byId.values

        let startOfToday = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        var s = TokenStats()
        for t in all where t.timestamp >= startOfToday {
            s.todayTurns += 1
            s.todayContext += Int64(t.contextTokens)
            s.todayCacheRead += Int64(t.cacheReadTokens)
            s.todayOutput += Int64(t.outputTokens)
            s.todayThinking += Int64(t.thinkingTokens)
        }
        s.recentInteractions = Array(all.sorted { $0.timestamp > $1.timestamp }.prefix(3))
        for a in anomalyById.values where a.ts >= startOfToday {
            if a.final { s.anomalies.failures[a.kind, default: 0] += 1 } else { s.anomalies.retries[a.kind, default: 0] += 1 }
            s.anomalies.lastAt = max(s.anomalies.lastAt ?? 0, a.ts)
        }
        claudeAnomalies = s.anomalies

        // 按项目归因：Claude 这边用每轮所属文件的 cwd
        var byProject: [String: ProjectUsage] = [:]
        for (id, t) in byId where t.timestamp >= startOfToday {
            guard let path = idPath[id], let cwd = sessionCwd(of: path) else { continue }
            var p = byProject[cwd] ?? ProjectUsage(path: cwd)
            p.turns += 1
            p.ctx += Int64(t.contextTokens)
            p.out += Int64(t.outputTokens)
            p.think += Int64(t.thinkingTokens)
            if !p.clis.contains("Claude") { p.clis.append("Claude") }
            byProject[cwd] = p
        }
        mergeCodexProjects(into: &byProject, startOfToday: startOfToday)
        s.todayByProject = byProject.values.sorted { $0.ctx > $1.ctx }
        return s
    }

    /// Codex 的今日用量按会话文件的 cwd 归并。口径与 codexUsageToday 一致：
    /// `total_token_usage` 是**该会话累计**，每个文件取最后一条非空的再相加。
    func mergeCodexProjects(into byProject: inout [String: ProjectUsage], startOfToday: TimeInterval) {
        let now = Date().timeIntervalSince1970
        for (path, _) in codexSessionFiles(modifiedWithin: now - startOfToday) {
            guard let cwd = sessionCwd(of: path),
                  let u = codexFileUsage(path: path, startOfToday: startOfToday) else { continue }
            var p = byProject[cwd] ?? ProjectUsage(path: cwd)
            p.turns += u.requests
            p.ctx += u.ctx
            p.out += u.out
            p.think += u.think
            if !p.clis.contains("Codex") { p.clis.append("Codex") }
            byProject[cwd] = p
        }
    }

    // MARK: 各 CLI 今日用量

    /// Codex：`token_count` 事件的 `info.total_token_usage` 是**该会话的累计值** → 每个会话文件取最后一条非空的，再跨文件相加。
    /// 跨零点继续的会话：减掉零点前最后一条累计，只算今天的量。
    func codexUsageToday(startOfToday: TimeInterval) -> CLIUsage {
        var u = CLIUsage(name: "Codex")
        var seen = Set<String>()
        for (path, mtime) in codexSessionFiles(modifiedWithin: Date().timeIntervalSince1970 - startOfToday) {
            seen.insert(path)
            guard let one = codexFileUsage(path: path, mtime: mtime, startOfToday: startOfToday) else { continue }
            u.ctx += one.ctx
            u.cacheRead += one.cacheRead
            u.out += one.out
            u.think += one.think
            u.requests += one.requests
        }
        codexUsageStates = codexUsageStates.filter { seen.contains($0.key) || $0.value.day == startOfToday }
        if codexUsageStates.count > 256 {
            let todaySeen = codexUsageStates.filter { seen.contains($0.key) }
            if todaySeen.count <= 256 {
                codexUsageStates = todaySeen
            } else {
                codexUsageStates = Dictionary(uniqueKeysWithValues: Array(todaySeen.sorted { $0.key < $1.key }.prefix(256)))
            }
        }
        codexBaseline = codexBaseline.filter { seen.contains($0.key) || $0.value.day == startOfToday }
        if codexBaseline.count > 256 {
            let todaySeen = codexBaseline.filter { seen.contains($0.key) }
            if todaySeen.count <= 256 {
                codexBaseline = todaySeen
            } else {
                codexBaseline = Dictionary(uniqueKeysWithValues: Array(todaySeen.sorted { $0.key < $1.key }.prefix(256)))
            }
        }
        if !u.hasTokens { u.note = L("今日无调用", "No calls today") }
        return u
    }

    /// 单个 Codex 会话文件的累计用量（`total_token_usage` 是该会话累计 → 取最后一条非空的）。
    /// 按 `mtime + size + inode + 头部 256B 指纹` 做增量追加读取，仅在截断、重写、跨日或 inode 变更时全量重读，
    /// 并且仅在 `LineReader.read` 成功后才提交状态。
    func codexFileUsage(path: String, mtime: TimeInterval? = nil,
                        startOfToday: TimeInterval = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970) -> CLIUsage? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let mod = attrs[.modificationDate] as? Date else { return nil }
        let mt = mtime ?? mod.timeIntervalSince1970
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0

        func buildUsage(_ st: CodexUsageFileState) -> CLIUsage {
            var acc = CLIUsage(name: "Codex")
            if let last = st.last {
                acc.ctx = max(0, last.usage.ctx - st.base.ctx)
                acc.cacheRead = max(0, last.usage.cacheRead - st.base.cacheRead)
                acc.out = max(0, last.usage.out - st.base.out)
                acc.think = max(0, last.usage.think - st.base.think)
            }
            acc.requests = st.requests
            return acc
        }

        if let existing = codexUsageStates[path],
           existing.day == startOfToday,
           existing.mtime == mt,
           existing.size == size,
           existing.inode == inode {
            return buildUsage(existing)
        }

        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        let head = (try? fh.read(upToCount: Int(min(size, 256)))) ?? Data()

        let canAppend: Bool
        var st: CodexUsageFileState
        if let existing = codexUsageStates[path],
           existing.day == startOfToday,
           existing.inode == inode,
           existing.offset > 0,
           size >= existing.offset,
           existing.head == head {
            canAppend = true
            st = existing
        } else {
            canAppend = false
            st = CodexUsageFileState(day: startOfToday)
        }

        let startOffset: UInt64 = canAppend ? st.offset : 0
        let marker = Data("\"token_count\"".utf8)
        let nullInfo = Data("\"info\":null".utf8)
        do {
            let endOffset = try LineReader.read(fh, from: startOffset, to: size) { line, _ in
                guard line.range(of: marker) != nil, line.range(of: nullInfo) == nil,
                      let e = Self.codexTokenEvent(String(decoding: line, as: UTF8.self)) else { return }
                if e.ts < startOfToday {
                    st.base = e.usage
                    st.prevSnap = (e.usage.ctx, e.usage.out)
                } else {
                    let snap = (e.usage.ctx, e.usage.out)
                    if st.prevSnap.map({ $0 != snap }) ?? true { st.requests += 1 }
                    st.prevSnap = snap
                }
                st.last = e
            }
            st.offset = endOffset
            st.mtime = mt
            st.size = size
            st.inode = inode
            st.head = head
            st.day = startOfToday
            codexUsageStates[path] = st
            codexBaseline[path] = (startOfToday, st.base)
            return buildUsage(st)
        } catch {
            return nil
        }
    }

    /// 一行 token_count 事件 → (时刻, 会话累计)；不是这种行就 nil
    static func codexTokenEvent(_ line: String) -> (ts: TimeInterval, usage: CLIUsage)? {
        guard line.contains("\"type\":\"token_count\""), !line.contains("\"info\":null"),
              let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = findTokenInfoStatic(json),
              let t = info["total_token_usage"] as? [String: Any] else { return nil }
        func n64(_ k: String) -> Int64 { Int64((t[k] as? NSNumber)?.intValue ?? 0) }
        var u = CLIUsage(name: "Codex")
        u.ctx = n64("input_tokens"); u.cacheRead = n64("cached_input_tokens")
        u.out = n64("output_tokens"); u.think = n64("reasoning_output_tokens")
        return (Fmt.parseISODate(json["timestamp"] as? String ?? "") ?? 0, u)
    }

    /// 零点前最后一条会话累计（跨零点继续的会话，今天的量要减掉它）。用 `LineReader` 分块读取，避免 UTF-8 跨块损坏。
    func codexPreMidnight(path: String, startOfToday: TimeInterval) -> CLIUsage {
        if let b = codexBaseline[path], b.day == startOfToday { return b.usage }
        var base = CLIUsage(name: "Codex")
        guard let fh = FileHandle(forReadingAtPath: path) else { return base }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        let marker = Data("\"token_count\"".utf8)
        _ = try? LineReader.read(fh, from: 0, to: size) { line, _ in
            guard line.range(of: marker) != nil,
                  let e = Self.codexTokenEvent(String(decoding: line, as: UTF8.self)),
                  e.ts < startOfToday else { return }
            base = e.usage
        }
        codexBaseline[path] = (startOfToday, base)
        return base
    }

    func findTokenInfo(_ x: Any) -> [String: Any]? { Self.findTokenInfoStatic(x) }

    static func findTokenInfoStatic(_ x: Any) -> [String: Any]? {
        guard let d = x as? [String: Any] else { return nil }
        if d["total_token_usage"] != nil { return d }
        for v in d.values { if let r = findTokenInfoStatic(v) { return r } }
        return nil
    }

    /// Grok：`signals.json` 只有 `turnCount` 与当前上下文占用，没有累计 token
    func grokUsageToday(startOfToday: TimeInterval) -> CLIUsage {
        var u = CLIUsage(name: "Grok")
        let fm = FileManager.default
        let root = "\(home)/.grok/sessions"
        guard let dirs = try? fm.contentsOfDirectory(atPath: root) else {
            u.note = L("本地无 token 统计", "No local token stats")
            return u
        }
        var seen = Set<String>()
        for d in dirs {
            guard let subs = try? fm.contentsOfDirectory(atPath: "\(root)/\(d)") else { continue }
            for sub in subs {
                let path = "\(root)/\(d)/\(sub)/signals.json"
                guard let attrs = try? fm.attributesOfItem(atPath: path),
                      let mod = attrs[.modificationDate] as? Date,
                      mod.timeIntervalSince1970 >= startOfToday else { continue }
                let mtime = mod.timeIntervalSince1970
                seen.insert(path)
                if let c = grokTurnCache[path], c.mtime == mtime, c.day == startOfToday {
                    u.turns += c.turns
                    continue
                }
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                      let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let turns = (j["turnCount"] as? NSNumber)?.intValue ?? 0
                grokTurnCache[path] = (mtime, startOfToday, turns)
                u.turns += turns
            }
        }
        grokTurnCache = grokTurnCache.filter { seen.contains($0.key) || $0.value.day == startOfToday }
        u.note = u.turns > 0 ? L("本地无 token 统计，仅轮次", "No local token stats; turns only") : L("今日无调用", "No calls today")
        return u
    }

    public func scanCLIUsage(claude: TokenStats) -> [CLIUsage] {
        lock.lock(); defer { lock.unlock() }
        let startOfToday = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        var claudeRow = CLIUsage(name: "Claude Code")
        claudeRow.requests = claude.todayTurns
        claudeRow.ctx = claude.todayContext
        claudeRow.cacheRead = claude.todayCacheRead
        claudeRow.out = claude.todayOutput
        claudeRow.think = claude.todayThinking
        if !claudeRow.hasTokens { claudeRow.note = L("今日无调用", "No calls today") }

        var gemini = CLIUsage(name: "Gemini")
        gemini.note = L("本地无 token 统计（额度见上）", "No local token stats (see quota above)")      // conversations 是 SQLite，无 token 字段

        return [claudeRow, codexUsageToday(startOfToday: startOfToday), grokUsageToday(startOfToday: startOfToday), gemini]
    }
}
