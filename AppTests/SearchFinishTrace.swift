import Combine
import ProductSearch
import QuartzCore
import Search
import UIKit
import XCTest

/// 仅观察宿主窗口及 UIKit 公开通知。动画键用于诊断，不据动画数量推断 XCTest 的进程间空闲通知。
@MainActor
final class SearchFinishTrace {
    private var observers = Set<AnyCancellable>()
    private var start = ProcessInfo.processInfo.systemUptime
    private var events: [String] = []
    private var keyboard: CGRect?
    private(set) var shown = 0
    private(set) var hidden = 0

    private var elapsed: Int {
        Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
    }

    func begin() {
        start = ProcessInfo.processInfo.systemUptime
        let center = NotificationCenter.default
        for name in [
            UIResponder.keyboardWillShowNotification, UIResponder.keyboardDidShowNotification,
            UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification,
            UIResponder.keyboardDidChangeFrameNotification,
        ] {
            center.publisher(for: name).sink { [weak self] note in
                self?.changed(note)
            }.store(in: &observers)
        }
    }

    private func changed(_ note: Notification) {
        let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        switch note.name {
        case UIResponder.keyboardDidShowNotification:
            shown += 1
            keyboard = end
        case UIResponder.keyboardDidHideNotification:
            hidden += 1
            keyboard = nil
        case UIResponder.keyboardDidChangeFrameNotification:
            if keyboard != nil, let end {
                keyboard = end
            }
        default: break
        }
        events.append("\(elapsed)ms \(note.name.rawValue) frame=\(String(describing: end))")
    }

    func keyboardVisible(in window: UIWindow) -> Bool {
        guard let keyboard, !keyboard.isEmpty else { return false }
        return UIAccessibility.convertToScreenCoordinates(window.bounds, in: window).intersects(keyboard)
    }

    var keyboardDismissed: Bool {
        shown > 0 && hidden > 0 && keyboard == nil
    }

    func finish() {
        observers.removeAll()
        let log = events.joined(separator: "\n")
        XCTContext.runActivity(named: "搜索、键盘与转场记录") { activity in
            let notes = XCTAttachment(string: log)
            notes.name = "搜索页面事件与动画"
            notes.lifetime = .keepAlways
            activity.add(notes)
        }
    }

    func record(_ stage: String, host: SearchStableFilterHost, controller: UISearchController?, shot: Bool = false) {
        let window = host.canvas.window
        let root = window.rootViewController
        let field = controller?.searchBar.searchTextField
        let state = [
            "\(elapsed)ms \(stage) phase=\(host.snapshot.phase) round=\(host.snapshot.queryRound)",
            "GET=\(host.requests.count) inFlight=\(host.page.controller.inFlightCount)",
            "active=\(controller?.isActive == true) firstResponder=\(field?.isFirstResponder == true)",
            "fieldInWindow=\(field?.window === window) text=\(field?.text ?? "-")",
            "presenting=\(controller?.isBeingPresented == true) dismissing=\(controller?.isBeingDismissed == true)",
            "searchTransition=\(controller?.transitionCoordinator != nil)",
            "rootTransition=\(root?.transitionCoordinator != nil) modal=\(root?.presentedViewController != nil)",
            "show=\(shown) hide=\(hidden) keyboardVisible=\(keyboardVisible(in: window))",
            "animationsEnabled=\(UIView.areAnimationsEnabled)",
        ].joined(separator: " ")
        let animations = layerAnimations(window.layer)
        events.append("\(state) animations=\(animations.count)\n" + animations.joined(separator: "\n"))
        guard shot else { return }
        let image = ProductVisualRender.image(window)
        XCTContext.runActivity(named: stage) { activity in
            let capture = XCTAttachment(image: image)
            capture.name = stage
            capture.lifetime = .keepAlways
            activity.add(capture)
        }
    }

    private func layerAnimations(_ root: CALayer) -> [String] {
        var data: [String] = []
        func visit(_ layer: CALayer, path: String) {
            for key in layer.animationKeys() ?? [] {
                guard let animation = layer.animation(forKey: key) else { continue }
                data.append("layer=\(path) key=\(key) duration=\(animation.duration) "
                    + "repeat=\(animation.repeatCount) repeatDuration=\(animation.repeatDuration) "
                    + "speed=\(animation.speed) removedAtEnd=\(animation.isRemovedOnCompletion)")
            }
            for (index, child) in (layer.sublayers ?? []).enumerated() {
                visit(child, path: "\(path).\(index)")
            }
        }
        visit(root, path: "window")
        return data
    }
}
