import SwiftUI
import Trade
import UIKit

/// 系统分享面板（APP-13s F6）：`UIActivityViewController`，条目为图片文件地址（按分享顺序）+ 当前文案。用户点【分享】才交来一次请求；
/// 面板关掉（完成或取消）用 `completionWithItemsHandler` 回报，页面只清掉这次交接、不弹提示（「已交接」不当成「已送达」）。
/// 放在分享页的背景里：宿主是一个不参与布局与点击的空控制器，面板从它所在的层级弹出。
struct SystemShareSheetHost: UIViewControllerRepresentable {
    let request: ShareHandoffRequest?
    let canPresent: @MainActor (Int) -> Bool
    let onFinish: @MainActor @Sendable (_ id: Int, _ outcome: ShareHandoffOutcome) -> Void

    final class Coordinator {
        /// 已经弹过的请求（同一请求不重复弹）。
        var presented: Int?
        weak var activeSheet: UIActivityViewController?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context _: Context) -> UIViewController {
        let host = UIViewController()
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        return host
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        let coordinator = context.coordinator
        guard let request else {
            coordinator.presented = nil
            coordinator.activeSheet?.dismiss(animated: false)
            coordinator.activeSheet = nil
            return
        }
        guard coordinator.presented != request.id else { return }
        coordinator.presented = request.id
        let finish = onFinish
        let sheet = UIActivityViewController(activityItems: request.items, applicationActivities: nil)
        coordinator.activeSheet = sheet
        // 只走系统分享，不把保存图片当作分享成功。应用相册写入仍走单独的权限入口。
        sheet.excludedActivityTypes = [.saveToCameraRoll]
        sheet.completionWithItemsHandler = { _, completed, _, _ in
            MainActor.assumeIsolated {
                finish(request.id, completed ? .completed : .cancelled)
            }
        }
        sheet.popoverPresentationController?.sourceView = host.view
        sheet.popoverPresentationController?.sourceRect = host.view.bounds
        // 不在本次视图更新里弹：下一轮主线程再弹；宿主不在窗口里或已有弹出层时按取消结束这次交接
        Task { @MainActor in
            guard coordinator.presented == request.id, canPresent(request.id),
                  host.view.window != nil, host.presentedViewController == nil else {
                finish(request.id, .cancelled)
                return
            }
            host.present(sheet, animated: true)
        }
    }
}
