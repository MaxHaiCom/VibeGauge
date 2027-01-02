import Cocoa
import SwiftUI
import os

struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 唯一横滑切 Tab 容器：macOS 只把滚动事件派给光标下最深的可滚动视图，
/// 统一在此处理横向滑动（AppKit 已按自然滚动给方向，带 `armed` 单次锁），
/// 开启 overlay 细滚动条，并在 `resetKey` 变更时把滚动位置归零。
final class SwipeScrollView: NSScrollView {
    var onSwipe: ((Int) -> Void)?
    var lastResetKey: String = ""
    private let log = Logger(subsystem: "com.haifeng.vibegauge", category: "swipe")
    private var accum: CGFloat = 0
    private var lastAt: TimeInterval = 0
    private var armed = true

    override func scrollWheel(with e: NSEvent) {
        let dx = e.scrollingDeltaX
        let dy = e.scrollingDeltaY
        let hasPhase = e.phase != [] || e.momentumPhase != []
        if e.phase == .began || e.phase == .cancelled { accum = 0; armed = true }

        guard abs(dx) > abs(dy) * 1.5 else {
            accum = 0
            super.scrollWheel(with: e)
            return
        }
        guard e.momentumPhase == [] else { return }
        if hasPhase && !armed { return }

        accum += dx
        let threshold: CGFloat = e.hasPreciseScrollingDeltas ? 45 : 3
        let now = Date().timeIntervalSince1970
        if abs(accum) >= threshold, now - lastAt > 0.25 {
            let step = accum < 0 ? 1 : -1
            log.debug("swipe accum=\(self.accum) step=\(step) phase=\(e.phase.rawValue)")
            accum = 0
            lastAt = now
            if hasPhase { armed = false }
            onSwipe?(step)
        }
    }
}

struct SwipeScroll<Content: View>: NSViewRepresentable {
    let resetKey: String
    let content: Content
    let onSwipe: (Int) -> Void
    let onHeight: (CGFloat) -> Void

    final class Coordinator {
        var lastHeight: CGFloat = 0
        var lastResetKey: String = ""
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func makeMeasuredView(coordinator: Coordinator) -> AnyView {
        AnyView(
            content.background(
                GeometryReader { geo in
                    Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                }
            ).onPreferenceChange(ContentHeightKey.self) { h in
                guard h > 0, abs(h - coordinator.lastHeight) > 1 else { return }
                coordinator.lastHeight = h
                DispatchQueue.main.async { onHeight(h) }
            }
        )
    }

    func makeNSView(context: Context) -> SwipeScrollView {
        let sv = SwipeScrollView()
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        sv.drawsBackground = false
        sv.onSwipe = onSwipe
        sv.lastResetKey = resetKey
        context.coordinator.lastResetKey = resetKey

        let host = NSHostingView(rootView: makeMeasuredView(coordinator: context.coordinator))
        host.translatesAutoresizingMaskIntoConstraints = false
        sv.documentView = host
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: sv.contentView.topAnchor),
            host.leadingAnchor.constraint(equalTo: sv.contentView.leadingAnchor),
            host.widthAnchor.constraint(equalTo: sv.contentView.widthAnchor)
        ])
        return sv
    }

    func updateNSView(_ sv: SwipeScrollView, context: Context) {
        sv.onSwipe = onSwipe
        if let host = sv.documentView as? NSHostingView<AnyView> {
            host.rootView = makeMeasuredView(coordinator: context.coordinator)
        }
        if context.coordinator.lastResetKey != resetKey {
            context.coordinator.lastResetKey = resetKey
            sv.lastResetKey = resetKey
            sv.contentView.scroll(to: .zero)
            sv.reflectScrolledClipView(sv.contentView)
        }
    }
}
