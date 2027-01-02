import Foundation

/// API 记账代理的安装 / 状态。代理本体是 Resources/vibegauge-proxy.py（纯 stdlib Python），
/// 安装时拷到 ~/.config/vibegauge/ 并注册 LaunchAgent（登录自启、崩溃自拉），不依赖 VibeGauge 存活。
final class ProxyManager {
    static let shared = ProxyManager()

    /// 配置的端口：默认 18790，被别的程序占了可改 `defaults write com.haifeng.vibegauge proxyPort 18791`，
    /// 再在菜单里重装代理 —— 只在安装时写进 LaunchAgent 的 VIBEGAUGE_PROXY_PORT。
    var configuredPort: Int { Self.validPort(UserDefaults.standard.integer(forKey: "proxyPort")) }
    /// 实际在用的端口：已安装就以 LaunchAgent 里写的为准（改了配置但没重装时，代理还在旧端口上跑），
    /// 探活、界面前缀、覆盖体检都读这个。
    var port: Int {
        guard let data = FileManager.default.contents(atPath: plistPath),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let raw = (plist["EnvironmentVariables"] as? [String: Any])?["VIBEGAUGE_PROXY_PORT"] as? String,
              let installed = Int(raw) else { return configuredPort }
        return Self.validPort(installed)
    }
    static func validPort(_ v: Int) -> Int { (1024...65535).contains(v) ? v : 18790 }
    let label = "com.haifeng.vibegauge.proxy"
    private let home = FileManager.default.homeDirectoryForCurrentUser.path

    var dir: String { "\(home)/.config/vibegauge" }
    var scriptPath: String { "\(dir)/vibegauge-proxy.py" }
    var callsPath: String { "\(dir)/api-calls.jsonl" }
    var quotaPath: String { "\(dir)/api-quota.json" }
    var logPath: String { "\(dir)/proxy.log" }
    var plistPath: String { "\(home)/Library/LaunchAgents/\(label).plist" }
    var prefix: String { "http://127.0.0.1:\(port)/" }

    var isInstalled: Bool { FileManager.default.fileExists(atPath: plistPath) }

    struct Health {
        var calls: Int
        var parsed: Int
        var errors: Int
        var uptime: Int
        var hosts: [String]
    }

    /// 专用禁代理、无缓存、禁重定向的本机探活会话（复用单例避免碎片）
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    private static let healthSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = [:]
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }()

    /// 同步探活，超时 0.4s；nil = 没在跑（独立加锁 Box 防超时后数据竞争）
    func health() -> Health? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/_vibegauge/health") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 0.4
        final class Box { let lock = NSLock(); var value: Health? }
        let box = Box()
        let sema = DispatchSemaphore(value: 0)
        let task = Self.healthSession.dataTask(with: req) { data, _, _ in
            if let data = data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], j["ok"] as? Bool == true {
                let h = Health(calls: j["calls"] as? Int ?? 0, parsed: j["parsed"] as? Int ?? 0, errors: j["errors"] as? Int ?? 0,
                               uptime: j["uptime_s"] as? Int ?? 0, hosts: j["hosts"] as? [String] ?? [])
                box.lock.lock(); box.value = h; box.lock.unlock()
            }
            sema.signal()
        }
        task.resume()
        if sema.wait(timeout: .now() + 0.5) == .timedOut { task.cancel() }
        box.lock.lock(); defer { box.lock.unlock() }
        return box.value
    }

    /// 用 `PropertyListSerialization` 生成安全 XML plist，彻底消除路径含 `&`/`<`/`>` 导致的损坏或注入。
    static func buildPlistData(label: String, scriptPath: String, logPath: String, port: Int) throws -> Data {
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/python3", scriptPath],
            "EnvironmentVariables": [
                "VIBEGAUGE_PROXY_PORT": String(validPort(port)),
                "PYTHONUNBUFFERED": "1"
            ],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    private var bundledScript: String? { Bundle.main.path(forResource: "vibegauge-proxy", ofType: "py") }

    /// 把 App 包里的脚本拷到 ~/.config/vibegauge/（内容不同才覆盖），返回是否有更新
    @discardableResult
    private func syncScript() throws -> Bool {
        guard let src = bundledScript else {
            throw NSError(domain: "VibeGauge", code: 1, userInfo: [NSLocalizedDescriptionKey: L("App 包里没有 vibegauge-proxy.py（build.sh 没拷？）", "vibegauge-proxy.py is missing from the app bundle (was it omitted by build.sh?)")])
        }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
        // launchd 会先打开日志再启动 Python，预先建好才能从第一行起就是私有文件。
        if !FileManager.default.fileExists(atPath: logPath) {
            guard FileManager.default.createFile(atPath: logPath, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logPath)
        let new = try Data(contentsOf: URL(fileURLWithPath: src))
        if let old = try? Data(contentsOf: URL(fileURLWithPath: scriptPath)), old == new {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptPath)
            return false
        }
        try new.write(to: URL(fileURLWithPath: scriptPath), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptPath)
        return true
    }

    func install() throws {
        // 没装 Xcode 命令行工具时 /usr/bin/python3 只是个占位程序，LaunchAgent 会一直起不来还反复重试
        guard Self.pythonWorks() else {
            throw NSError(domain: "VibeGauge", code: 2, userInfo: [NSLocalizedDescriptionKey:
                L("python3 不可用：请先在终端运行 xcode-select --install 安装命令行工具", "python3 is unavailable: run `xcode-select --install` in Terminal first")])
        }
        try syncScript()
        let plistData = try Self.buildPlistData(label: label, scriptPath: scriptPath, logPath: logPath, port: configuredPort)
        try FileManager.default.createDirectory(atPath: "\(home)/Library/LaunchAgents", withIntermediateDirectories: true)
        try plistData.write(to: URL(fileURLWithPath: plistPath), options: .atomic)
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])          // 已有就先卸，忽略失败
        let rc = launchctl(["bootstrap", "gui/\(getuid())", plistPath])
        if rc != 0 {
            try? FileManager.default.removeItem(atPath: plistPath)
            throw NSError(domain: "VibeGauge", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: L("launchctl bootstrap 失败 rc=\(rc)，看 \(logPath)", "launchctl bootstrap failed (rc=\(rc)); see \(logPath)")])
        }
        // launchctl 成功只说明任务注册了：等它真的在端口上应答才算装好（端口被占、脚本报错都会在这里暴露）。
        // 应答的必须是刚起来的这个实例：运行了很久的是早就占着端口的另一个代理进程，本次安装其实没起来
        var stale = false
        for _ in 0..<15 {
            if let h = health() {
                if h.uptime < 30 { return }
                stale = true
            }
            usleep(200_000)
        }
        // 未能确认新代理健康：回滚卸载，避免 KeepAlive 崩溃循环刷爆日志
        uninstall()
        if stale {
            throw NSError(domain: "VibeGauge", code: 4, userInfo: [NSLocalizedDescriptionKey:
                L("端口 \(configuredPort) 已被另一个代理进程占用（不是刚安装的这个），先结束它再装", "Port \(configuredPort) is held by another proxy process (not the one just installed); stop it and retry")])
        }
        throw NSError(domain: "VibeGauge", code: 3, userInfo: [NSLocalizedDescriptionKey:
            L("代理已注册但没有在 127.0.0.1:\(configuredPort) 应答（端口被占用或启动报错），看 \(logPath)",
              "Proxy registered but not answering on 127.0.0.1:\(configuredPort) (port in use or startup error); see \(logPath)")])
    }

    static func pythonWorks() -> Bool {
        // 先检查 xcode-select 路径，避免未装 CLT 时调 /usr/bin/python3 触发系统弹窗
        let clt = Process()
        clt.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        clt.arguments = ["-p"]
        clt.standardOutput = FileHandle.nullDevice
        clt.standardError = FileHandle.nullDevice
        do { try clt.run(); clt.waitUntilExit() } catch { return false }
        guard clt.terminationStatus == 0 else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-c", "import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return false }
        if done.wait(timeout: .now() + 5) == .timedOut { p.terminate(); return false }
        return p.terminationStatus == 0
    }

    func uninstall() {
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(atPath: plistPath)
    }

    /// App 启动时：已安装且包里脚本更新了 → 覆盖并重启代理
    func syncIfInstalled() {
        guard isInstalled else { return }
        if (try? syncScript()) == true {
            _ = launchctl(["kickstart", "-k", "gui/\(getuid())/\(label)"])
        }
    }

    private func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }
}

/// 状态栏桥接：Claude Code / agy 刷新状态栏时会把官方额度交给状态栏命令，
/// 桥接脚本（Resources/vibegauge-statusline.py）截下一份写到 ~/.config/vibegauge/，再原样转交用户原来的状态栏。
/// 只在用户点「连接」时改对方的 settings.json（脚本先备份），「断开」还原。
final class StatuslineBridge {
    static let shared = StatuslineBridge()
    enum Tool: String, CaseIterable { case claude, agy }

    private let home = FileManager.default.homeDirectoryForCurrentUser.path
    private var dir: String { "\(home)/.config/vibegauge" }
    private var scriptPath: String { "\(dir)/vibegauge-statusline.py" }
    /// 连接 / 断开一次只做一个：两个开关连点时，两个脚本进程不会同时改配置
    private let lock = NSLock()
    private var settingsCache: [String: (mtime: TimeInterval, json: [String: Any])] = [:]

    func settingsPath(_ tool: Tool) -> String {
        tool == .claude ? "\(home)/.claude/settings.json" : "\(home)/.gemini/antigravity-cli/settings.json"
    }

    private func cachedSettings(_ path: String) -> [String: Any]? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let mod = attrs[.modificationDate] as? Date else {
            lock.lock(); settingsCache[path] = nil; lock.unlock()
            return nil
        }
        let mtime = mod.timeIntervalSince1970
        lock.lock()
        if let c = settingsCache[path], c.mtime == mtime { lock.unlock(); return c.json }
        lock.unlock()
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        lock.lock(); settingsCache[path] = (mtime, json); lock.unlock()
        return json
    }

    /// 装了这个 CLI 才提供连接（看它的配置目录在不在）
    func toolInstalled(_ tool: Tool) -> Bool {
        FileManager.default.fileExists(atPath: tool == .claude ? "\(home)/.claude" : "\(home)/.gemini/antigravity-cli")
    }

    /// 对方配置里的状态栏命令就是本脚本 = 已连接
    func isConnected(_ tool: Tool) -> Bool {
        guard let json = cachedSettings(settingsPath(tool)),
              let sl = json["statusLine"] as? [String: Any], let cmd = sl["command"] as? String else { return false }
        return cmd.contains("vibegauge-statusline.py")
    }

    func connect(_ tool: Tool) throws {
        lock.lock(); defer { lock.unlock() }
        guard ProxyManager.pythonWorks() else {
            throw NSError(domain: "VibeGauge", code: 2, userInfo: [NSLocalizedDescriptionKey:
                L("python3 不可用：请先在终端运行 xcode-select --install 安装命令行工具", "python3 is unavailable: run `xcode-select --install` in Terminal first")])
        }
        try syncScript()
        try runScript(["--install", tool.rawValue])
        settingsCache[settingsPath(tool)] = nil
    }

    func disconnect(_ tool: Tool) throws {
        lock.lock(); defer { lock.unlock() }
        try runScript(["--uninstall", tool.rawValue])
        settingsCache[settingsPath(tool)] = nil
    }

    private static let hookCommandRegex = try? NSRegularExpression(pattern: #"^/usr/bin/python3\s+(?:'[^']*vibegauge-statusline\.py'|"[^"]*vibegauge-statusline\.py"|\S*vibegauge-statusline\.py)\s+--hook\s+claude$"#)

    /// 兼容含空格 HOME 的 `shlex.quote` 路径，并校验无 `matcher` 键，与 Python `is_our_hook` 对齐。
    static func hooksConnected(in json: [String: Any]?) -> Bool {
        guard let hooks = json?["hooks"] as? [String: Any], let re = hookCommandRegex else { return false }
        return hooks.values.contains { groups in
            (groups as? [[String: Any]] ?? []).contains { g in
                guard g["matcher"] == nil else { return false }
                return (g["hooks"] as? [[String: Any]] ?? []).contains { item in
                    guard let cmd = item["command"] as? String else { return false }
                    let ns = cmd as NSString
                    return re.firstMatch(in: cmd, range: NSRange(location: 0, length: ns.length)) != nil
                }
            }
        }
    }

    /// 待处理会话 Hook 已写进 Claude Code 配置（hooks 里有本脚本的 --hook 命令）
    func hooksConnected() -> Bool {
        Self.hooksConnected(in: cachedSettings(settingsPath(.claude)))
    }

    func connectHooks() throws {
        lock.lock(); defer { lock.unlock() }
        guard ProxyManager.pythonWorks() else {
            throw NSError(domain: "VibeGauge", code: 2, userInfo: [NSLocalizedDescriptionKey:
                L("python3 不可用：请先在终端运行 xcode-select --install 安装命令行工具", "python3 is unavailable: run `xcode-select --install` in Terminal first")])
        }
        try syncScript()
        try runScript(["--install-hooks", "claude"])
        settingsCache[settingsPath(.claude)] = nil
    }

    func disconnectHooks() throws {
        lock.lock(); defer { lock.unlock() }
        try runScript(["--uninstall-hooks", "claude"])
        settingsCache[settingsPath(.claude)] = nil
    }

    /// App 启动时：连着的话把包里新版脚本同步过去（内容相同不写）
    func syncIfConnected() {
        guard Tool.allCases.contains(where: isConnected) || hooksConnected() else { return }
        try? syncScript()
    }

    private func syncScript() throws {
        guard let src = Bundle.main.path(forResource: "vibegauge-statusline", ofType: "py") else {
            throw NSError(domain: "VibeGauge", code: 1, userInfo: [NSLocalizedDescriptionKey: L("App 包里没有 vibegauge-statusline.py", "vibegauge-statusline.py is missing from the app bundle")])
        }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // 已有目录也收紧：状态文件里的原命令会被执行，目录必须只有自己能写
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
        let new = try Data(contentsOf: URL(fileURLWithPath: src))
        if FileManager.default.contents(atPath: scriptPath) != new {
            try new.write(to: URL(fileURLWithPath: scriptPath), options: .atomic)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptPath)
    }

    private func runScript(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [scriptPath] + args
        let err = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        final class ErrBox { let lock = NSLock(); var data = Data() }
        let box = ErrBox()
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            box.lock.lock(); if box.data.count < 65536 { box.data.append(d.prefix(65536 - box.data.count)) }; box.lock.unlock()
        }
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        let timedOut = done.wait(timeout: .now() + 15) == .timedOut
        if timedOut {
            p.terminate()
            if done.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL) }
        }
        err.fileHandleForReading.readabilityHandler = nil
        if timedOut {
            throw NSError(domain: "VibeGauge", code: -9, userInfo: [NSLocalizedDescriptionKey: L("脚本执行超时", "Script timed out")])
        }
        guard p.terminationStatus == 0 else {
            box.lock.lock(); let msg = String(data: box.data, encoding: .utf8) ?? ""; box.lock.unlock()
            throw NSError(domain: "VibeGauge", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey:
                msg.isEmpty ? L("python3 不可用（需要 Xcode 命令行工具）", "python3 unavailable (Xcode Command Line Tools required)") : msg])
        }
    }
}
