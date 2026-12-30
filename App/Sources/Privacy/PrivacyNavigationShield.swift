import SwiftUI
import UIKit

/// NavigationStack 的系统返回键和独立承载的底栏不受外层 SwiftUI 遮罩的读屏限制。
/// 仅在弹窗覆盖栈顶页时隔离所在导航容器。阅读协议和关闭弹窗均移除隔离，保留原页面和滚动位置。
struct PrivacyNavigationShield: UIViewControllerRepresentable {
    func makeUIViewController(context _: Context) -> Host {
        Host()
    }

    func updateUIViewController(_ host: Host, context _: Context) {
        host.cover()
    }

    static func dismantleUIViewController(_ host: Host, coordinator _: ()) {
        host.restore()
    }

    @MainActor final class Host: UIViewController {
        private weak var container: UIView?
        private weak var bar: UIView?
        private var barHidden = false
        private var wasHidden = false
        private var wasEnabled = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            cover()
        }

        override func viewWillDisappear(_ animated: Bool) {
            restore()
            super.viewWillDisappear(animated)
        }

        func cover() {
            // 过渡中的旧页面也可能收到更新，不能让它盖住新推入的协议正文。
            guard let nav = navigationController, let view = nav.topViewController?.viewIfLoaded,
                  view !== container, viewIfLoaded?.isDescendant(of: view) == true else { return }
            restore()
            bar = nav.navigationBar
            barHidden = nav.navigationBar.accessibilityElementsHidden
            nav.navigationBar.accessibilityElementsHidden = true
            container = view
            wasHidden = view.accessibilityElementsHidden
            wasEnabled = view.isUserInteractionEnabled
            view.accessibilityElementsHidden = true
            view.isUserInteractionEnabled = false
        }

        func restore() {
            guard container != nil || bar != nil else { return }
            bar?.accessibilityElementsHidden = barHidden
            bar = nil
            container?.accessibilityElementsHidden = wasHidden
            container?.isUserInteractionEnabled = wasEnabled
            container = nil
        }
    }
}
