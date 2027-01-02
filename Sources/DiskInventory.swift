import Foundation

// 磁盘盘点：AI 工具目录占用、按保留期清理会话记录
extension ProcessScanner {
    // MARK: 磁盘占用与会话日志治理

    /// 保留天数（`defaults write com.haifeng.vibegauge logRetentionDays 60` 可改，下限 7 天）
    public var logRetentionDays: Int {
        let v = UserDefaults.standard.integer(forKey: "logRetentionDays")
        return v >= 7 ? v : 30
    }

    /// 保留期硬下限 7 天：本工具自己要读近两天的会话文件算额度，太短会把还在用的删掉
    public static func effectiveRetention(_ days: Int) -> Int { max(7, days) }

    /// 允许按年龄清理的目录：只有「会话记录」。删掉的后果写在 note 里，面板要原样显示给用户看。
    /// 绝不放进来的：sqlite 运行库（删了工具会坏）、plugins/skills（是安装的东西）、
    /// generated_images/downloads（是用户资产）。这些只统计、不提供按钮。
    var purgeableDirs: [(path: String, label: String, note: String)] {
        var dirs: [(path: String, label: String, note: String)] = [
            ("\(home)/.codex/sessions", L("Codex 会话记录", "Codex sessions"), L("删掉就不能 --resume 这些旧会话", "Deleting prevents --resume for these sessions")),
            ("\(home)/.grok/sessions", L("Grok 会话记录", "Grok sessions"), L("删掉就不能回看这些旧会话", "Deleting removes access to these past sessions")),
            ("\(home)/.claude/projects", L("Claude 会话记录", "Claude sessions"), L("删掉就不能 --resume / --continue 这些旧会话", "Deleting prevents --resume / --continue for these sessions"))
        ]
        let claudeMacProjects = "\(home)/.config/claude-mac/projects"
        if FileManager.default.fileExists(atPath: claudeMacProjects) {
            dirs.append((claudeMacProjects, L("Claude (claude-mac) 记录", "Claude (claude-mac)"), L("删掉就不能 --resume / --continue 这些旧会话", "Deleting prevents --resume / --continue for these sessions")))
        }
        return dirs
    }

    /// 只统计不清理的大块（让用户自己判断，而不是我们替他删）
    var reportOnlyPaths: [(path: String, label: String, note: String)] {
        [("\(home)/.codex/logs_2.sqlite", L("Codex 日志库", "Codex log database"), L("运行时数据库，删了会弄坏 Codex", "Runtime database; deleting breaks Codex")),
         ("\(home)/.codex/thread_history_1.sqlite", L("Codex 会话库", "Codex session database"), L("运行时数据库，删了会弄坏 Codex", "Runtime database; deleting breaks Codex")),
         ("\(home)/.codex/generated_images", L("Codex 生成的图片", "Codex generated images"), L("你的产物，自己决定", "Your assets; decide yourself")),
         ("\(home)/.grok/downloads", L("Grok 下载", "Grok downloads"), L("你的产物，自己决定", "Your assets; decide yourself")),
         ("\(home)/.codex/plugins", L("Codex 插件", "Codex plugins"), L("装上的东西，不是缓存", "Installed content, not a cache")),
         ("\(home)/.claude/plugins", L("Claude 插件", "Claude plugins"), L("装上的东西，不是缓存", "Installed content, not a cache")),
         ("\(home)/.cache/uv", L("uv 包缓存", "uv package cache"), L("只统计不清理，需要时运行 uv cache clean", "Report only; run uv cache clean if needed")),
         ("\(home)/.bun/install/cache", L("Bun 包缓存", "Bun package cache"), L("只统计不清理，需要时运行 bun pm cache rm", "Report only; run bun pm cache rm if needed")),
         ("\(home)/.cache/huggingface", L("Hugging Face 缓存", "Hugging Face cache"), L("只统计不清理（本地模型权重）", "Report only (local model weights)"))]
    }

    /// 纯原生遍历目录计算文件数、字节数及超期部分（跳过符号链接，零子进程、无 shell 拼接）
    private func measureDirectory(_ path: String, olderThan cutoff: TimeInterval? = nil) -> (bytes: Int64, files: Int, oldBytes: Int64, oldFiles: Int) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return (0, 0, 0, 0) }
        if !isDir.boolValue {
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value else { return (0, 0, 0, 0) }
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let isOld = cutoff.map { mtime < $0 } ?? false
            return (size, 1, isOld ? size : 0, isOld ? 1 : 0)
        }
        guard let en = fm.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsPackageDescendants]
        ) else { return (0, 0, 0, 0) }
        var totalBytes: Int64 = 0, totalFiles = 0, oldBytes: Int64 = 0, oldFiles = 0
        while let url = en.nextObject() as? URL {
            autoreleasepool {
                guard let v = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]) else { return }
                if v.isSymbolicLink == true { en.skipDescendants(); return }
                guard v.isRegularFile == true else { return }
                let size = Int64(v.fileSize ?? 0)
                totalBytes += size
                totalFiles += 1
                if let cutoff, let mt = v.contentModificationDate, mt.timeIntervalSince1970 < cutoff {
                    oldBytes += size
                    oldFiles += 1
                }
            }
        }
        return (totalBytes, totalFiles, oldBytes, oldFiles)
    }

    /// 原生遍历（10 分钟节流）；磁盘 I/O 与主扫描锁解耦，仅用 `diskLock` 保护 `diskCache`
    public func scanDisk() -> (items: [DiskItem], totalGB: Double) {
        let now = Date().timeIntervalSince1970
        diskLock.lock()
        if let c = diskCache, now - c.at < 600 {
            diskLock.unlock()
            return (c.items, c.totalGB)
        }
        diskLock.unlock()
        let retention = logRetentionDays
        let pDirs = purgeableDirs
        let rPaths = reportOnlyPaths

        let cutoff = now - Double(retention) * 86400
        var items: [DiskItem] = []

        for d in pDirs {
            guard FileManager.default.fileExists(atPath: d.path) else { continue }
            let m = measureDirectory(d.path, olderThan: cutoff)
            var it = DiskItem(path: d.path, label: d.label, purgeable: true, note: d.note)
            it.files = m.files
            it.totalMB = Double(m.bytes) / 1_048_576
            it.oldFiles = m.oldFiles
            it.oldMB = Double(m.oldBytes) / 1_048_576
            items.append(it)
        }

        for r in rPaths {
            guard FileManager.default.fileExists(atPath: r.path) else { continue }
            let m = measureDirectory(r.path)
            let mb = Double(m.bytes) / 1_048_576
            if mb < 50 { continue }        // 小块不占版面
            items.append(DiskItem(path: r.path, label: r.label, totalMB: mb, purgeable: false, note: r.note))
        }

        var totalGB = 0.0
        for root in [".codex", ".grok", ".claude", ".config/claude-mac", ".gemini"] {
            let p = "\(home)/\(root)"
            guard FileManager.default.fileExists(atPath: p) else { continue }
            totalGB += Double(measureDirectory(p).bytes) / 1_073_741_824.0
        }

        items.sort { $0.totalMB > $1.totalMB }
        diskLock.lock()
        diskCache = (now, items, totalGB)
        diskLock.unlock()
        return (items, totalGB)
    }

    /// 非阻塞读取磁盘盘点缓存；未采集或已过期时在独立 `diskQueue` 上异步刷新并回调 `onDiskUpdated`。
    func cachedDisk(triggerRefresh: Bool = true) -> (items: [DiskItem], totalGB: Double, ready: Bool) {
        let now = Date().timeIntervalSince1970
        diskLock.lock()
        let cached = diskCache
        let expired = cached.map { now - $0.at >= 600 } ?? true
        let shouldStart = triggerRefresh && expired && !diskInFlight
        if shouldStart { diskInFlight = true }
        diskLock.unlock()
        if shouldStart {
            diskQueue.async { [weak self] in
                guard let self else { return }
                _ = self.scanDisk()
                self.diskLock.lock()
                self.diskInFlight = false
                let callback = self.onDiskUpdated
                self.diskLock.unlock()
                callback?()
            }
        }
        if let cached { return (cached.items, cached.totalGB, true) }
        return ([], 0, false)
    }

    /// 启动时异步预热磁盘目录与 NPX 缓存，不阻塞主扫描或菜单打开。
    public func prefetchDiskIfNeeded() {
        _ = cachedDisk(triggerRefresh: true)
        _ = cachedNPXCacheMB(triggerRefresh: true)
    }

    /// 清理超过保留期的会话记录。**放回收站而不是 rm** —— 误删了还能捞回来。
    /// 四道闸：目录必须在白名单里、必须是普通文件、mtime 必须早于截止点、保留期下限 7 天。
    public func purgeOldSessionLogs(olderThanDays: Int) -> (files: Int, freedMB: Double, failed: Int) {
        let days = Self.effectiveRetention(olderThanDays)
        let cutoff = Date().timeIntervalSince1970 - Double(days) * 86400
        let fm = FileManager.default
        var files = 0, failed = 0
        var freed = 0.0

        for d in purgeableDirs {
            let root = URL(fileURLWithPath: d.path).resolvingSymlinksInPath().standardizedFileURL
            guard let e = fm.enumerator(at: URL(fileURLWithPath: d.path),
                                        includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey]) else { continue }
            for case let url as URL in e {
                guard let v = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                      v.isSymbolicLink == false,
                      url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root.path + "/"), // 闸 1：解析链接后仍在白名单目录
                      v.isRegularFile == true,                                  // 闸 2：只动普通文件
                      let mt = v.contentModificationDate, mt.timeIntervalSince1970 < cutoff  // 闸 3：确实够旧
                else { continue }
                let size = Double(v.fileSize ?? 0) / 1_048_576
                do {
                    try fm.trashItem(at: url, resultingItemURL: nil)            // 闸 4：进回收站，可恢复
                    files += 1
                    freed += size
                } catch {
                    failed += 1
                }
            }
        }
        diskLock.lock()
        diskCache = nil
        diskLock.unlock()
        log.notice("清理会话记录：\(days) 天前，\(files) 个文件，\(Int(freed)) MB，失败 \(failed)")
        return (files, freed, failed)
    }

    func npxCacheSizeMB() -> Double {
        let now = Date().timeIntervalSince1970
        diskLock.lock()
        if let c = npxCache, now - c.at < 300 {
            diskLock.unlock()
            return c.mb
        }
        diskLock.unlock()
        let npxPath = "\(home)/.npm/_npx"
        let mb = Double(measureDirectory(npxPath).bytes) / 1_048_576
        diskLock.lock()
        npxCache = (mb, now)
        diskLock.unlock()
        return mb
    }

    /// 非阻塞读取 NPX 缓存大小；过期或未采集时投递到 `diskQueue` 异步计算。
    func cachedNPXCacheMB(triggerRefresh: Bool = true) -> Double {
        let now = Date().timeIntervalSince1970
        diskLock.lock()
        let cached = npxCache
        let expired = cached.map { now - $0.at >= 300 } ?? true
        let shouldStart = triggerRefresh && expired && !npxInFlight
        if shouldStart { npxInFlight = true }
        diskLock.unlock()
        if shouldStart {
            diskQueue.async { [weak self] in
                guard let self else { return }
                _ = self.npxCacheSizeMB()
                self.diskLock.lock()
                self.npxInFlight = false
                let callback = self.onDiskUpdated
                self.diskLock.unlock()
                callback?()
            }
        }
        return cached?.mb ?? 0
    }
}
