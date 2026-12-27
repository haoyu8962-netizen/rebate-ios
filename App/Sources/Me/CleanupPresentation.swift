import SwiftUI
import UIKit

/// 重试可以同步产生下一个失败。系统确认框完全关闭后才提交新提示，避免同一轮展示两个弹窗。
struct CleanupPresentation: UIViewControllerRepresentable {
    let failure: Int?
    let me: AppMe

    func makeUIViewController(context _: Context) -> Host {
        Host()
    }

    func updateUIViewController(_ host: Host, context _: Context) {
        host.receive(failure, from: me)
    }

    static func dismantleUIViewController(_ host: Host, coordinator _: ()) {
        host.receive(nil, from: nil)
    }

    @MainActor
    final class Host: UIViewController {
        private weak var me: AppMe?
        private var request: Int?
        private var shown: (id: Int, alert: UIAlertController)?
        private var transitioning = false
        private var scheduled = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            schedule()
        }

        func receive(_ failure: Int?, from me: AppMe?) {
            self.me = me
            request = failure
            schedule()
        }

        /// 撤回同意会同时清空导航栈，本次渲染完成后再展示，避免打断系统退栈。
        private func schedule() {
            guard !scheduled, request != nil || shown != nil else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.scheduled = false
                self?.sync()
            }
        }

        private func sync() {
            guard !transitioning else { return }
            if let shown, shown.alert.presentingViewController != nil {
                guard shown.id != request else { return }
                end(shown.alert)
                return
            }
            shown = nil
            guard let me, let request, viewIfLoaded?.window != nil,
                  me.deps.withdraw.failed == request else { return }
            let texts = me.deps.texts
            let alert = UIAlertController(title: texts.text("privacy_center.withdraw_failed"), message: nil,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: texts.text("me.close"), style: .cancel) { [weak me] _ in
                me?.dismissWithdrawFailed(request)
            })
            alert.addAction(UIAlertAction(title: texts.text("me.retry"), style: .default) { [weak me] _ in
                me?.retryWithdrawCleanup(request)
            })
            transitioning = true
            shown = (request, alert)
            present(alert, animated: true) { [weak self] in
                self?.transitioning = false
                self?.sync()
            }
        }

        /// 按钮点按后，UIKit 已启动退出动画。主动清除时则只关闭自己展示的提示，不动客服半屏。
        private func end(_ alert: UIAlertController) {
            transitioning = true
            if alert.isBeingDismissed, let transition = alert.transitionCoordinator,
               transition.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.finished() }) {
                return
            }
            alert.dismiss(animated: true) { [weak self] in self?.finished() }
        }

        private func finished() {
            transitioning = false
            shown = nil
            sync()
        }
    }
}
