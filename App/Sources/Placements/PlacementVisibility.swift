import HomeCore
import SwiftUI

/// 以窗口和沿途滚动容器的交集为准，纵向被截断或横滑到屏幕之外都不计曝光。
struct PlacementVisibility: UIViewRepresentable {
    let report: () -> Void

    func makeUIView(context _: Context) -> Probe {
        let probe = Probe()
        probe.report = report
        return probe
    }

    func updateUIView(_ view: Probe, context _: Context) {
        view.report = report
    }

    static func dismantleUIView(_ view: Probe, coordinator _: ()) {
        view.stop()
        view.report = nil
    }

    final class Probe: UIView {
        var report: (() -> Void)?
        private var watcher: Task<Void, Never>?
        private var tracker = ExposureTracker(sectionId: "", slot: 0)
        private var didReport = false
        private var start = ContinuousClock.now

        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard window != nil, !didReport else { return }
            start = .now
            watcher = Task { @MainActor [weak self] in
                while !Task.isCancelled, self?.sample() == true {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }

        func stop() {
            watcher?.cancel()
            watcher = nil
            tracker = ExposureTracker(sectionId: "", slot: 0)
        }

        private func sample() -> Bool {
            guard let window, !didReport else { return false }
            // 只计算本次挂载的可见间隔，不读取或传出设备开机时刻。
            let elapsed = start.duration(to: .now).components
            let millis = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            guard tracker.onVisible(tMs: millis, ratio: fraction(in: window), stay: 0) else { return true }
            didReport = true
            report?()
            return false
        }

        private func fraction(in window: UIWindow) -> Double {
            guard !bounds.isEmpty else { return 0 }
            let rect = convert(bounds, to: window)
            var visible = rect.intersection(window.bounds.inset(by: window.safeAreaInsets))
            var parent = superview
            while let view = parent {
                guard view.alpha > 0.01, !view.isHidden, !visible.isEmpty else { return 0 }
                if view.clipsToBounds || view is UIScrollView {
                    visible = visible.intersection(view.convert(view.bounds, to: window))
                }
                parent = view.superview
            }
            guard !visible.isEmpty, !rect.isEmpty else { return 0 }
            return (visible.width * visible.height) / (rect.width * rect.height)
        }
    }
}
