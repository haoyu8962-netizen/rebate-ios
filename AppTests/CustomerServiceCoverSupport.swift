import BridgeHost
@testable import Couli
import MeCore
import Router
import SwiftUI
import UIKit
import Web
import XCTest

/// 可以停在半途的全屏转场：`holding` 为真时停住，由用例调 `finish()` 放行。
@MainActor
final class CsCoverTransition: NSObject, UIViewControllerTransitioningDelegate, UIViewControllerAnimatedTransitioning {
    var holding = false
    private var pending: (any UIViewControllerContextTransitioning)?

    var isHeld: Bool {
        pending != nil
    }

    func finish() {
        let context = pending
        pending = nil
        context?.completeTransition(true)
    }

    func animationController(
        forPresented _: UIViewController, presenting _: UIViewController, source _: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        self
    }

    func animationController(forDismissed _: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        self
    }

    func transitionDuration(using _: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        0.1
    }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        if let controller = context.viewController(forKey: .to), let view = context.view(forKey: .to) {
            view.frame = context.finalFrame(for: controller)
            // 进场的面板放最上面；退场时底页放在正在离开的面板下面。
            if controller.isBeingPresented {
                context.containerView.addSubview(view)
            } else {
                context.containerView.insertSubview(view, at: 0)
            }
        }
        pending = context
        if !holding {
            finish()
        }
    }
}

/// 盖在客服页上面的模态。`translucent` 不会把下面的 WebView 移出窗口，只查 `webView.window` 的判断会漏掉它。
enum CsCoverModal: CaseIterable {
    case alert, sheet, translucent, opaque

    @MainActor
    func make() -> UIViewController {
        if self == .alert {
            return UIAlertController(title: "cover", message: nil, preferredStyle: .alert)
        }
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        switch self {
        case .alert, .sheet: controller.modalPresentationStyle = .pageSheet
        case .translucent: controller.modalPresentationStyle = .overFullScreen
        case .opaque: controller.modalPresentationStyle = .fullScreen
        }
        return controller
    }
}

/// 把 `CsBridgeRig` 已加载好的真实客服页改挂到指定位置：窗口根部，或（多层）全屏面板里。
/// 页面外包生产的 `MeOverlays`，所以失败半屏是真的弹出来。强持有 rig：Router 以 unowned 引用 AppRouting，不能早于用例释放。
@MainActor
final class CsCoverStage {
    enum Place: Equatable {
        /// 窗口根控制器本身就是客服页（对照组）。
        case root
        /// 全屏面板。`depth` 是面板层数；`pushed` 为真时客服页是面板内导航栈的第二页，与登录页打开帮助一致。
        case cover(depth: Int = 1, pushed: Bool = true)
    }

    let rig: CsBridgeRig
    let window: UIWindow
    let transition = CsCoverTransition()
    /// 承载客服页的最外层控制器（根控制器或最上面的全屏面板）。
    private(set) var front = UIViewController()
    private var base = UIViewController()
    private var closed = false

    init(_ rig: CsBridgeRig) throws {
        self.rig = rig
        window = try XCTUnwrap(rig.controller.webView.window, "夹具前提：客服页已在窗口里")
    }

    /// `holdsEntrance` 为真时返回时进场转场仍停在半途。
    func mount(_ place: Place, holdsEntrance: Bool = false) async throws {
        // 先等旧承载视图完全离场，它迟到的 onDisappear 不能落在新承载视图的 onAppear 之后。
        window.rootViewController = UIViewController()
        await waitUntil("旧承载视图没有离场") { self.rig.controller.webView.window == nil }
        await settle()
        switch place {
        case .root:
            base = page(loginID: nil)
            front = base
            window.rootViewController = base
        case let .cover(depth, pushed):
            try await mountCover(depth: depth, pushed: pushed, holdsEntrance: holdsEntrance)
        }
        window.layoutIfNeeded()
        await waitUntil("客服页没有挂进窗口") {
            self.rig.controller.webView.window === self.window && !self.rig.controller.webView.bounds.isEmpty
        }
        await settle()
        XCTAssertTrue(window.isKeyWindow, "夹具前提")
        XCTAssertNil(front.presentedViewController, "夹具前提：客服页上面没有东西")
    }

    private func mountCover(depth: Int, pushed: Bool, holdsEntrance: Bool) async throws {
        // 与生产的登录模态相同：帮助页在登录页之上。栈顶不变，页面不会被当作出栈。
        let login = RouteDestination(route: RoutePolicy.login)
        rig.app.router.path = [login, rig.page]
        base = UIViewController()
        window.rootViewController = base
        var presenter = base
        for _ in 1..<depth {
            let middle = UIViewController()
            middle.modalPresentationStyle = .fullScreen
            await present(middle, on: presenter)
            presenter = middle
        }
        let host = page(loginID: login.id)
        if pushed {
            let navigation = UINavigationController()
            navigation.setNavigationBarHidden(true, animated: false)
            navigation.viewControllers = [UIViewController(), host]
            front = navigation
        } else {
            front = host
        }
        front.modalPresentationStyle = .fullScreen
        front.transitioningDelegate = transition
        guard holdsEntrance else {
            await present(front, on: presenter)
            return
        }
        transition.holding = true
        presenter.present(front, animated: true)
        await waitUntil("进场转场没有开始") { self.transition.isHeld }
        XCTAssertTrue(front.isBeingPresented, "夹具前提：仍在进场")
    }

    private func page(loginID: UUID?) -> UIViewController {
        let app = rig.app
        return UIHostingController(
            rootView: TrustedWebScreen(controller: rig.controller)
                .modifier(MeOverlays(cs: rig.entry, withdraw: app.me.deps.withdraw, me: app.me, loginID: loginID))
                .environmentObject(app.router)
                .environmentObject(app.login)
        )
    }

    private func present(_ controller: UIViewController, on presenter: UIViewController) async {
        presenter.present(controller, animated: false)
        await waitUntil("面板没有显示") {
            presenter.presentedViewController === controller && !controller.isBeingPresented
                && controller.viewIfLoaded?.window === self.window
        }
    }

    // MARK: - 转场与遮挡

    func finishEntrance() async {
        transition.holding = false
        transition.finish()
        await waitUntil("进场没有结束") { !self.front.isBeingPresented }
        await settle()
    }

    func beginDismissal() async {
        transition.holding = true
        front.presentingViewController?.dismiss(animated: true)
        await waitUntil("退场转场没有开始") { self.transition.isHeld }
        XCTAssertTrue(front.isBeingDismissed, "夹具前提：仍在退场")
    }

    func finishDismissal() async {
        transition.holding = false
        transition.finish()
        await waitUntil("退场没有结束") { self.front.presentingViewController == nil }
        await settle()
    }

    func cover(with modal: UIViewController) async {
        await present(modal, on: front)
        await settle()
    }

    func uncover() async {
        front.dismiss(animated: false)
        await waitUntil("遮挡没有收起") { self.front.presentedViewController == nil }
        await settle()
    }

    /// 可重复调用；要先于 `rig.close()`。
    func close() {
        guard !closed else { return }
        closed = true
        transition.holding = false
        transition.finish()
        if base.presentedViewController != nil {
            base.dismiss(animated: false)
        }
    }

    // MARK: - 点击

    /// 第 `count` 次回包；数量不够时抛错，不越界。
    func reply(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async throws -> CsBridgeReply {
        let all = try await rig.waitReplies(count, file: file, line: line)
        return try XCTUnwrap(all.count >= count ? all[count - 1] : nil, "没有回包", file: file, line: line)
    }

    /// 点一次并等到真的去打开客服；返回这次尝试的序号，结果仍挂着。
    func tapStarts(_ label: String = "", file: StaticString = #filePath, line: UInt = #line) async throws -> Int {
        let index = rig.ports.attempts.count
        try await rig.tap()
        let deadline = Date().addingTimeInterval(3)
        while rig.ports.attempts.count == index, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        _ = try XCTUnwrap(
            rig.ports.attempts.count == index + 1 ? index : nil, "可见的客服页没有打开客服 \(label)", file: file, line: line
        )
        XCTAssertEqual(rig.ports.attempts.last, MeSamples.kf, label, file: file, line: line)
        return index
    }

    /// 点一次，成功打开，`replies` 是到此为止的回包总数。
    func tapOpens(
        replies: Int, _ label: String = "", file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let index = try await tapStarts(label, file: file, line: line)
        rig.ports.finish(index, opened: true)
        let last = try await reply(replies, file: file, line: line)
        XCTAssertEqual(last.code, BridgeCode.ok, label, file: file, line: line)
        XCTAssertEqual(last.opened, true, label, file: file, line: line)
    }

    /// 点一次，被拒绝：不去打开、不出半屏。
    func tapIsRefused(
        replies: Int, _ label: String = "", file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let (attempts, shown) = (rig.ports.attempts.count, rig.shown.count)
        try await rig.tap()
        let last = try await reply(replies, file: file, line: line)
        XCTAssertNotEqual(last.code, BridgeCode.ok, label, file: file, line: line)
        await settle()
        XCTAssertEqual(rig.ports.attempts.count, attempts, "不能打开客服 \(label)", file: file, line: line)
        XCTAssertEqual(rig.shown.count, shown, "不能出半屏 \(label)", file: file, line: line)
    }
}
