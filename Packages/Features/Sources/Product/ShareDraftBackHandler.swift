import SwiftUI
import UIKit

/// 仅在当前分享页有未应用草稿时安装。保留系统返回按钮与原生手势的命中范围，
/// 在开始出栈前请求确认；全屏看图、页面被覆盖或草稿消失时恢复原行为。
struct ShareDraftBackHandler: UIViewControllerRepresentable {
    let confirm: @MainActor () -> Void

    func makeUIViewController(context _: Context) -> Host {
        let host = Host()
        host.view.isUserInteractionEnabled = false
        host.confirm = confirm
        return host
    }

    func updateUIViewController(_ host: Host, context _: Context) {
        host.confirm = confirm
        host.installIfVisible()
    }

    static func dismantleUIViewController(_ host: Host, coordinator _: ()) {
        host.restore()
    }

    private struct SavedGesture {
        weak var recognizer: UIGestureRecognizer?
        weak var delegate: UIGestureRecognizerDelegate?
    }

    final class Host: UIViewController, UIGestureRecognizerDelegate {
        var confirm: @MainActor () -> Void = {}
        private weak var owner: UIViewController?
        private let identifier = UIAction.Identifier(rawValue: UUID().uuidString)
        private var previousAction: UIAction?
        private var gestures: [SavedGesture] = []

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installIfVisible()
        }

        override func viewWillDisappear(_ animated: Bool) {
            restore()
            super.viewWillDisappear(animated)
        }

        func installIfVisible() {
            guard owner == nil, viewIfLoaded?.window != nil, let navigationController,
                  let screen = navigationController.topViewController,
                  view.isDescendant(of: screen.view) else { return }
            owner = screen
            previousAction = screen.navigationItem.backAction
            screen.navigationItem.backAction = UIAction(identifier: identifier) { [weak self] _ in
                self?.confirm()
            }
            observe(navigationController.interactivePopGestureRecognizer)
            if #available(iOS 26.0, *) {
                observe(navigationController.interactiveContentPopGestureRecognizer)
            }
        }

        private func observe(_ gesture: UIGestureRecognizer?) {
            guard let gesture, gesture.delegate !== self else { return }
            gestures.append(SavedGesture(recognizer: gesture, delegate: gesture.delegate))
            gesture.delegate = self
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            let previous = gestures.first { $0.recognizer === gestureRecognizer }?.delegate
            guard previous?.gestureRecognizerShouldBegin?(gestureRecognizer) != false else { return false }
            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: view)
                let forward = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -velocity.x : velocity.x
                guard forward > abs(velocity.y) else { return false }
            }
            confirm()
            return false
        }

        func restore() {
            if let item = owner?.navigationItem, item.backAction?.identifier == identifier {
                item.backAction = previousAction
            }
            for saved in gestures where saved.recognizer?.delegate === self {
                saved.recognizer?.delegate = saved.delegate
            }
            gestures.removeAll()
            previousAction = nil
            owner = nil
        }
    }
}
