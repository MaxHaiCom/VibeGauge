import Foundation
import os

/// 界面双语：面板右下角切过就用那个（UserDefaults `uiLanguage` = zh / en），没切过跟随系统首选语言。
/// 结果缓存在内存里，避免每帧 `L()` 都查询 `UserDefaults`；监听偏好变化及手动切语言时自动刷新。
private final class LanguageCache {
    static let shared = LanguageCache()
    private let lock = OSAllocatedUnfairLock<Bool>(initialState: LanguageCache.read())
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.refresh()
        }
    }

    static func read() -> Bool {
        switch UserDefaults.standard.string(forKey: "uiLanguage") {
        case "zh": return true
        case "en": return false
        default: return Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
        }
    }

    var isChinese: Bool { lock.withLock { $0 } }

    func refresh() {
        let value = Self.read()
        lock.withLock { $0 = value }
    }
}

var isChineseUI: Bool { LanguageCache.shared.isChinese }
func invalidateLanguageCache() { LanguageCache.shared.refresh() }
@inline(__always) func L(_ zh: String, _ en: String) -> String { isChineseUI ? zh : en }
