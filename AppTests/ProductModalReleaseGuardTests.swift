@testable import Couli
import Foundation
import UIKit
import XCTest

/// 大图、优惠明细、反馈打开时，商品卡被迟到的结果更新：
/// - 弹层所在的内容没了（下架、换图、价格不可用）：弹层要退出，页面重新可读，后续操作照常；
/// - 弹层展示的数据没变：弹层不关，选择和页码不丢，用户自己关掉后照常继续。
///
/// 更新只走用户到得了的两条路：点购买得 30144 后的后台整卡重取；点购买、点【取消】后 open 才返回。
/// 是否恢复一律用下一步操作证明（发出请求、换页、触发客服），不读弹层标记，也不限定实现写法。
/// 测试进程没有开 VoiceOver，这里证明「焦点有处可落」；真正的落点见 `assertVoiceOverFocus`，须在设备上开读屏核对。
@MainActor
final class ProductModalReleaseGuardTests: XCTestCase {
    private typealias Card = ProductModalPage.Card

    private enum Modal: CaseIterable {
        case gallery, coupon, rebate, feedback

        var entry: String {
            switch self {
            case .gallery: "product.image.loaded"
            case .coupon: "product.coupon"
            case .rebate: "product.rebateInfo"
            case .feedback: "product.feedback.entry"
            }
        }

        var content: String {
            switch self {
            case .gallery: "product.gallery.viewer"
            case .coupon: "product.couponSheet"
            case .rebate: "product.disclaimer"
            case .feedback: "product.feedback.sheet"
            }
        }

        var close: String {
            switch self {
            case .gallery: "product.gallery.close"
            case .coupon, .rebate: content + ".close"
            case .feedback: "product.feedback.close"
            }
        }
    }

    private let run = UUID().uuidString
    private var page: ProductModalPage!

    override func setUp() async throws {
        try await super.setUp()
        guard !ProcessInfo.processInfo.arguments.contains(DebugFakeLoginServer.launchArgument) else {
            throw XCTSkip("本进程开着假服务：购买走假端口，这组不适用")
        }
        try A11yTree.enable(self)
        WalletStubProtocol.reset()
        ProductGalleryImages.install()
        let suite = "ProductModalReleaseGuardTests." + run
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let page = ProductModalPage(suite: suite, defaults: defaults)
        self.page = page
        addTeardownBlock { @MainActor in
            await page.close()
            ProductGalleryImages.uninstall()
            WalletStubProtocol.reset()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default
                .removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        }
    }

    override func tearDown() async throws {
        page = nil
        try await super.tearDown()
    }

    // MARK: - 对照：用户自己关闭

    func testClosingEachModalReturnsToAnOperablePage() async throws {
        try await page.open(card())
        for (index, modal) in Modal.allCases.enumerated() {
            try await present(modal)
            try await close(modal)
            await assertVoiceOverFocus(modal.entry)
            try await assertContactWorks(times: index + 1)
        }
        _ = try await page.buy(link: ProductModalPage.firstLink)
    }

    // MARK: - 下架

    func testOffShelfReloadReleasesGallery() async throws {
        try await checkOffShelf(.gallery)
    }

    func testOffShelfReloadReleasesCouponSheet() async throws {
        try await checkOffShelf(.coupon)
    }

    func testOffShelfReloadReleasesRebateSheet() async throws {
        try await checkOffShelf(.rebate)
    }

    func testOffShelfReloadReleasesFeedback() async throws {
        try await checkOffShelf(.feedback)
    }

    /// 取消购买只挡外跳：open 迟到返回已下架，仍会更新正开着大图的页面。
    func testLateOffShelfAfterCancelledPurchaseReleasesGallery() async throws {
        try await page.open(card())
        let purchase = try await page.buy(link: ProductModalPage.firstLink)
        try await cancelPurchase()
        try await present(.gallery)
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(purchase), "前提：取消后 open 仍在途")
        let late: Card = [
            "attempt_id": "attempt-1", "availability": "off_shelf", "price_changed": false,
            "quoted_at": "2026-12-28T10:05:00+08:00",
            "jump": ["primary": ["type": "h5", "value": "https://example.invalid/item"], "fallbacks": [Card]()],
        ]
        WalletStubProtocol.release(purchase, with: .envelope(code: 0, data: MeSamples.json(late), headers: [:]))
        await page.canvas.pump(1.2)
        try await assertRecovery(.gallery)
    }

    // MARK: - 换图

    /// 图集换了：旧大图退出，或留着但能关掉。之后新图能打开、背景仍被隔开，关闭后能购买。
    func testChangedImagesReleaseGalleryAndTheNewOneWorks() async throws {
        try await page.open(card(images: [1, 2]))
        let reload = try await page.startReload()
        try await present(.gallery)
        try await page.deliver(fresh(images: [3, 4]), to: reload)
        if page.presented {
            try await page.tap(Modal.gallery.close)
        }
        await assertGone(.gallery)
        try await assertContactWorks(times: 1)
        try await present(.gallery)
        await assertPosition("product.gallery.viewer.position", 1, of: 2)
        let requested = ProductGalleryImages.requested
        XCTAssertTrue(requested.contains(url(3)), "重新打开的是新图")
        try await close(.gallery)
        _ = try await page.buy(link: ProductModalPage.freshLink)
    }

    // MARK: - 价格不可用

    func testPriceUnavailableReleasesFeedbackForContactAndShop() async throws {
        try await checkPriceUnavailable(.feedback)
        XCTAssertFalse(page.has(Modal.feedback.entry), "没有报价就没有反馈入口")
    }

    func testPriceUnavailableReleasesCouponSheetForContactAndShop() async throws {
        try await checkPriceUnavailable(.coupon)
    }

    /// 券变了：旧的优惠明细不能继续展示，退出后用新卡购买。
    func testChangedCouponReleasesCouponSheet() async throws {
        try await page.open(card())
        let reload = try await page.startReload()
        try await present(.coupon)
        var changed = try fresh()
        changed["coupon_fen"] = 500
        changed["final_price_fen"] = 5178
        changed["est_net_price_fen"] = 5055
        await page.deliver(changed, to: reload)
        await assertGone(.coupon)
        try await assertContactWorks(times: 1)
        _ = try await page.buy(link: ProductModalPage.freshLink)
    }

    // MARK: - 展示的数据没变

    /// 只改价、图集相同：大图不关，停在正在看的那一张。
    func testPriceOnlyUpdateKeepsGalleryAtTheSameImage() async throws {
        try await page.open(card(images: [1, 2, 3]))
        let reload = try await page.startReload()
        try await present(.gallery)
        try await showNextImage()
        await assertPosition("product.gallery.viewer.position", 2, of: 3)
        var changed = try fresh(images: [1, 2, 3])
        changed["price_fen"] = 5978
        changed["final_price_fen"] = 4978
        changed["est_net_price_fen"] = 4855
        await page.deliver(changed, to: reload)
        assertStillOpen(.gallery)
        await assertPosition("product.gallery.viewer.position", 2, of: 3)
        try await close(.gallery)
        await assertPosition("product.gallery.position", 2, of: 3)
        try await assertContactWorks(times: 1)
        _ = try await page.buy(link: ProductModalPage.freshLink)
    }

    /// 只换图、报价相同：优惠明细不关，也不能被图集重建顺带解除隔离。
    func testImageOnlyUpdateKeepsCouponSheet() async throws {
        try await page.open(card(images: [1, 2]))
        let reload = try await page.startReload()
        try await present(.coupon)
        try await page.deliver(fresh(images: [3, 4]), to: reload)
        assertStillOpen(.coupon)
        try await close(.coupon)
        try await assertContactWorks(times: 1)
        _ = try await page.buy(link: ProductModalPage.freshLink)
    }

    /// 只换图、报价相同：反馈不关，已选原因还在。
    func testImageOnlyUpdateKeepsFeedbackDraft() async throws {
        let reason = "product.feedback.reason.price"
        try await page.open(card(images: [1, 2]))
        let reload = try await page.startReload()
        try await present(.feedback)
        try await page.tap(reason)
        let selected = await page.canvas.wait { $0.contains { $0.id == reason && $0.traits.contains(.selected) } }
        XCTAssertTrue(selected, "前提：已选原因")
        try await page.deliver(fresh(images: [3, 4]), to: reload)
        assertStillOpen(.feedback)
        let kept = try await page.element(reason)
        XCTAssertTrue(kept.traits.contains(.selected), "已选原因不能丢")
        try await close(.feedback)
        try await assertContactWorks(times: 1)
        _ = try await page.buy(link: ProductModalPage.freshLink)
    }
}

// MARK: - 步骤与判据

private extension ProductModalReleaseGuardTests {
    func url(_ number: Int) -> String {
        "https://\(ProductVisualCards.imageHost)/product-gallery/\(run)/\(number).png"
    }

    /// 有券、有返利说明、可反馈、可进店的商品卡。
    private func card(images: [Int] = [1, 2]) throws -> Card {
        var card = try ProductVisualCards.card("tb_coupon_range")
        card["rebate_basis"] = "normal"
        card["item_ref"] = "ref-modal"
        card["shop_entry"] = true
        card["image"] = images.first.map { url($0) }
        card["images"] = images.map { ["url": url($0)] }
        return card
    }

    /// 30144 后重取到的整卡：报价相同，链接换新，用来证明页面已换成这张卡。
    private func fresh(images: [Int] = [1, 2]) throws -> Card {
        var card = try card(images: images)
        card["link_id"] = ProductModalPage.freshLink
        return card
    }

    private func checkOffShelf(_ modal: Modal, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await page.open(card(), file: file, line: line)
        let reload = try await page.startReload(file: file, line: line)
        try await present(modal, file: file, line: line)
        var gone = try fresh()
        gone["availability"] = "off_shelf"
        await page.deliver(gone, to: reload, file: file, line: line)
        try await assertRecovery(modal, file: file, line: line)
    }

    private func checkPriceUnavailable(
        _ modal: Modal, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await page.open(card(), file: file, line: line)
        let reload = try await page.startReload(file: file, line: line)
        try await present(modal, file: file, line: line)
        var unpriced = try fresh()
        unpriced["availability"] = "price_unavailable"
        for field in ["price_fen", "coupon_fen", "final_price_fen", "est_net_price_fen"] {
            unpriced[field] = NSNull()
        }
        await page.deliver(unpriced, to: reload, file: file, line: line)
        await assertGone(modal, file: file, line: line)
        XCTAssertFalse(page.has("product.coupon"), "前提：页面已换成没有报价的卡", file: file, line: line)
        try await assertContactWorks(times: 1, file: file, line: line)
        // 进店另查反馈控制器是否仍在编辑，客服能点不代表进店也能点。
        try await page.tap("product.shop.enter", file: file, line: line)
        await authResetWait { page.shops.count == 1 }
        XCTAssertEqual(page.shops.count, 1, "弹层没了，进店应发出请求", file: file, line: line)
    }

    private func present(_ modal: Modal, file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertFalse(page.presented, "前提：没有别的弹层", file: file, line: line)
        try await page.tap(modal.entry, file: file, line: line)
        let shown = await page.canvas.wait { $0.contains { $0.id == modal.content } }
        XCTAssertTrue(shown, "\(modal) 没有打开", file: file, line: line)
        await page.canvas.pump(0.8)
        assertStillOpen(modal, file: file, line: line)
    }

    private func close(_ modal: Modal, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await page.tap(modal.close, file: file, line: line)
        await assertGone(modal, file: file, line: line)
    }

    /// 弹层在，读屏到不了下面的详情。
    private func assertStillOpen(_ modal: Modal, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(page.presented, "\(modal) 应开着", file: file, line: line)
        XCTAssertTrue(page.has(modal.content), "\(modal) 的内容应在", file: file, line: line)
        let behind = Set(page.elements.map(\.id)).intersection(["product.buy", "product.contact", "product.shop.enter"])
        XCTAssertEqual(behind, [], "\(modal) 开着时读屏不能到背景", file: file, line: line)
    }

    /// 系统弹层和它的内容都已退出。
    private func assertGone(_ modal: Modal, file: StaticString = #filePath, line: UInt = #line) async {
        let gone = await page.canvas.wait { nodes in
            !page.presented && !nodes.contains { $0.id == modal.content }
        }
        XCTAssertTrue(gone, "\(modal) 应退出，不能留下挡住页面的弹层", file: file, line: line)
    }

    /// 点客服真的触发。弹层标记没复位时，入口读不到或点了没反应。
    private func assertContactWorks(
        times: Int, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await page.tap("product.contact", file: file, line: line)
        XCTAssertEqual(page.contacts, Array(repeating: "ProductDetail", count: times), "客服应可用",
                       file: file, line: line)
    }

    /// 下架页：原因可读，找相似能真正打开搜索。
    private func assertRecovery(_ modal: Modal, file: StaticString = #filePath, line: UInt = #line) async throws {
        await assertGone(modal, file: file, line: line)
        let actions = ["product.similar", "product.searchByName"]
        let readable = await page.canvas.wait { nodes in
            nodes.contains { $0.id == "product.offShelf" } && nodes.contains { $0.isElement && actions.contains($0.id) }
        }
        XCTAssertTrue(readable, "\(modal) 退出后，下架页应对读屏开放\n\(A11yTree.dump(page.elements))",
                      file: file, line: line)
        let back = AppSearchTexts().text("product.back")
        XCTAssertFalse(back.isEmpty, "前提：返回的读屏名取得到", file: file, line: line)
        XCTAssertTrue(page.elements.contains { $0.isButton && $0.label == back }, "读屏能返回", file: file, line: line)
        let search = try XCTUnwrap(page.elements.first { actions.contains($0.id) }, file: file, line: line)
        XCTAssertTrue(A11yTree.activate(search), file: file, line: line)
        await authResetWait { page.router.path.count == 2 }
        XCTAssertEqual(page.router.path.map(\.route), ["ProductDetail", "Search"], "找相似应打开搜索",
                       file: file, line: line)
    }

    private func cancelPurchase() async throws {
        let panel = "purchase.opening"
        let shown = await page.canvas.wait { $0.contains { $0.isButton && $0.inside(panel) } }
        XCTAssertTrue(shown, "前提：购买加载层可取消")
        let cancel = try XCTUnwrap(page.elements.first { $0.isButton && $0.inside(panel) })
        XCTAssertTrue(A11yTree.activate(cancel))
        let closed = await page.canvas.wait { nodes in !nodes.contains { $0.id == panel } }
        XCTAssertTrue(closed, "前提：加载层已取消")
    }

    private func showNextImage() async throws {
        let target = page.elements.first {
            $0.traits.contains(.adjustable) && ($0.inside(Modal.gallery.content) || $0.id.hasPrefix("product.gallery."))
        }
        try XCTUnwrap(target, "大图没有读屏换图\n\(A11yTree.dump(page.elements))").object.accessibilityIncrement()
    }

    private func assertPosition(
        _ id: String, _ index: Int, of total: Int, file: StaticString = #filePath, line: UInt = #line
    ) async {
        let accepted = ["\(index)/\(total)", "第 \(index) 张，共 \(total) 张"]
        let matched = await page.canvas.wait { nodes in
            nodes.contains { $0.id == id && (accepted.contains($0.label) || accepted.contains($0.value)) }
        }
        XCTAssertTrue(matched, "\(id) 应为 \(accepted)", file: file, line: line)
    }

    /// 只在读屏已开启时核对系统给出的落点（同 LoginAgreementReturnTests）。
    private func assertVoiceOverFocus(_ id: String, file: StaticString = #filePath, line: UInt = #line) async {
        guard UIAccessibility.isVoiceOverRunning else { return }
        let reached = await page.canvas.wait { nodes in
            let focused = UIAccessibility.focusedElement(using: .notificationVoiceOver) as? NSObject
            return nodes.contains { $0.id == id && $0.isElement && $0.object === focused }
        }
        XCTAssertTrue(reached, "VoiceOver 焦点未回到 \(id)", file: file, line: line)
    }
}
