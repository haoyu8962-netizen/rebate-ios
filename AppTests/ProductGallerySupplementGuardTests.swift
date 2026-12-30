@testable import Couli
import DesignSystem
import Foundation
import Product
import Purchase
import Router
import SwiftUI
import UIKit
import XCTest

/// 识别卡只有 `image`，getProduct 随后补来 `images`：
/// - 同一商品、原有地址的顺序不变、只在末尾多出新图：页码、已有图片的结果和大图都保留，购买仍被大图挡住；
/// - 换商品，或原有图片被替换、插队、删减：大图退出，回到第 1 张，页面可操作。
///
/// 补取走真实链路（粘贴 → parse → 详情 → getProduct）。补取只填空字段、每页一次，所以多次追加与替换用
/// `controller.updateProduct` 送入。判据只看界面、图片请求和购买请求，不读图廊内部状态。
@MainActor
final class ProductGallerySupplementGuardTests: ProductSeedEnrichmentCase {
    private static let viewer = "product.gallery.viewer"
    private static let viewerClose = "product.gallery.close"
    private static let viewerPosition = "product.gallery.viewer.position"
    private static let position = "product.gallery.position"
    private static let loaded = "product.image.loaded"
    private static let failed = "product.image.failed"
    private static let retry = "product.gallery.retry"

    /// 每条用例一组新地址，不受图片缓存影响。
    private let run = UUID().uuidString

    override func setUp() async throws {
        try await super.setUp()
        ProductGalleryImages.install()
    }

    /// 清理块（拆页面、放行挂起请求）在这之前已经跑完。
    override func tearDown() async throws {
        ProductGalleryImages.uninstall()
        try await super.tearDown()
    }

    // MARK: - 只在末尾新增：保留

    func testSupplementKeepsOpenViewerAndLoadedImage() async throws {
        let screen = try await open([1])
        try await assertPicture(1, in: screen)
        let cover = try await openViewer(screen)
        try await assertPicture(1, in: screen)

        try await screen.flow.enrich(
            screen.detail, with: SeedSample.fresh(of: screen.seed, ["images": rows([1, 2, 3])])
        )
        await screen.canvas.pump(1.2)
        try assertViewerKept(cover, in: screen)
        await assertPosition(Self.viewerPosition, 1, of: 3, in: screen)
        try await assertPicture(1, in: screen)
        await assertRequests([1], "补来图片不能重取首图")
        try await assertPurchaseBlocked(screen)

        // 补来的图当场就能翻到。
        try await next(Self.viewerPosition, in: screen)
        await assertPosition(Self.viewerPosition, 2, of: 3, in: screen)
        try await assertPicture(2, in: screen)
        try assertViewerKept(cover, in: screen)

        try await closeViewer(screen)
        await assertPosition(Self.position, 2, of: 3, in: screen)
        try await assertPicture(2, in: screen)
        await assertRequests([1, 2], "每张图只取一次")
        try await assertPurchaseWorks(screen)
    }

    /// 连续追加两次，停在第 2 张：第二次要与上一次的图片比，不能只认进页时的那一组。
    func testRepeatedAppendsKeepTheCurrentPageInViewer() async throws {
        let screen = try await open([1, 2])
        try await assertPicture(1, in: screen)
        let cover = try await openViewer(screen)
        try await next(Self.viewerPosition, in: screen)
        await assertPosition(Self.viewerPosition, 2, of: 2, in: screen)
        try await assertPicture(2, in: screen)

        for total in [3, 4] {
            await update(screen, images: Array(1...total))
            try assertViewerKept(cover, in: screen)
            await assertPosition(Self.viewerPosition, 2, of: total, in: screen)
            try await assertPicture(2, in: screen)
            await assertRequests([1, 2], "追加到 \(total) 张，不重取已有的图")
        }
        try await assertPurchaseBlocked(screen)
        try await next(Self.viewerPosition, in: screen)
        await assertPosition(Self.viewerPosition, 3, of: 4, in: screen)
        try await assertPicture(3, in: screen)
        try await closeViewer(screen)
        await assertPosition(Self.position, 3, of: 4, in: screen)
        try await assertPurchaseWorks(screen)
    }

    func testAppendKeepsInlinePageWithoutViewer() async throws {
        let screen = try await open([1, 2])
        try await assertPicture(1, in: screen)
        try await next(Self.position, in: screen)
        try await assertPicture(2, in: screen)
        await update(screen, images: [1, 2, 3])
        await assertPosition(Self.position, 2, of: 3, in: screen)
        try await assertPicture(2, in: screen)
        await assertRequests([1, 2], "页内追加不重取已有的图")
        XCTAssertFalse(screen.presented, "追加图片不能自己打开大图")
        try await next(Self.position, in: screen)
        await assertPosition(Self.position, 3, of: 3, in: screen)
        try await assertPicture(3, in: screen)
    }

    /// 首图失败也是加载结果：补来新图不能替用户自动重试。
    func testAppendKeepsFailedImageUntilUserRetries() async throws {
        ProductGalleryImages.setBroken([url(1)])
        let screen = try await open([1])
        try await screen.element(Self.failed)
        ProductGalleryImages.setBroken([])
        await update(screen, images: [1, 2])
        await assertPosition(Self.position, 1, of: 2, in: screen)
        await assertRequests([1], "失败的图等用户重试")
        try await screen.element(Self.failed)
        try await screen.tap(Self.retry)
        try await assertPicture(1, in: screen)
        await assertRequests([1, 1], "用户重试才重取")
    }

    // MARK: - 换了内容：复位

    /// 先追加（保留）再替换第 2 张：复位的比较对象是最近一次的图片。
    func testReplacingAnAppendedImageReleasesViewer() async throws {
        let screen = try await open([1])
        try await assertPicture(1, in: screen)
        await update(screen, images: [1, 2])
        try await assertReset(screen, to: [1, 3], secondPicture: 3)
    }

    func testReplacingMainImageReleasesViewer() async throws {
        let screen = try await open([1, 2])
        try await assertReset(screen, main: 3, to: [3, 2], secondPicture: 2)
    }

    /// 原有的图都还在，但新图插在中间，当前页码已不是同一张。
    func testInsertingBeforeAnExistingImageReleasesViewer() async throws {
        let screen = try await open([1, 2])
        try await assertReset(screen, to: [1, 3, 2], secondPicture: 3)
    }

    func testRemovingAnImageReleasesViewer() async throws {
        let screen = try await open([1, 2, 3])
        try await assertReset(screen, to: [1, 3], secondPicture: 3)
    }

    /// 换了商品，即使首图相同、图片只多不少，也不能沿用上一件的大图和页码。
    func testAnotherProductReleasesViewerEvenWithAppendedImages() async throws {
        let screen = try await open([1, 2])
        try await assertReset(
            screen, to: [1, 2, 3], secondPicture: 2, changes: ["product_key": SeedSample.siblingKey], buys: false
        )
    }
}

// MARK: - 页面

/// 一页挂在窗口里的详情。强持有整套 App 组合，页面里的弱引用与 unowned 引用在用例期间一直有效。
@MainActor
private final class SupplementScreen {
    let flow: SeedFlow
    let detail: SeededDetail
    let seed: [String: Any]
    let canvas: A11yCanvas

    init(flow: SeedFlow, detail: SeededDetail, seed: [String: Any]) throws {
        self.flow = flow
        self.detail = detail
        self.seed = seed
        let page = detail.page
        canvas = try A11yCanvas(
            AnyView(
                ProductDetailScreen(config: page)
                    .purchaseOverlay(detail.purchase(), texts: page.texts, host: .detail)
            ),
            height: 956
        )
    }

    var cover: UIViewController? {
        canvas.window.rootViewController?.presentedViewController
    }

    var presented: Bool {
        cover != nil
    }

    /// 中心点在屏内、读屏能停留的元素（相邻页可能也在树里）。
    var elements: [A11yNode] {
        A11yTree.elements(canvas.window).filter {
            canvas.window.bounds.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
    }

    @discardableResult
    func element(_ id: String, file: StaticString = #filePath, line: UInt = #line) async throws -> A11yNode {
        let found = await canvas.wait { _ in self.elements.contains { $0.id == id } }
        XCTAssertTrue(found, "读屏到不了 \(id)\n\(A11yTree.dump(elements))", file: file, line: line)
        return try XCTUnwrap(elements.first { $0.id == id }, id, file: file, line: line)
    }

    func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let target = try await element(id, file: file, line: line)
        XCTAssertTrue(A11yTree.activate(target), "点不动 \(id)", file: file, line: line)
    }

    /// 先收起大图再拆窗口，并等 SwiftUI 与图片加载的收尾跑完，之后才轮到放开 App 组合。
    func close() async {
        canvas.window.rootViewController?.dismiss(animated: false)
        await canvas.pump(0.3)
        canvas.close()
        await authResetDrain()
    }
}

// MARK: - 步骤与判据

private extension ProductGallerySupplementGuardTests {
    func url(_ number: Int) -> String {
        "https://\(ProductVisualCards.imageHost)/product-gallery/\(run)/\(number).png"
    }

    func rows(_ numbers: [Int]) -> [[String: String]] {
        numbers.map { ["url": url($0)] }
    }

    /// 从识别结果进页。只有一张时与 parse 卡一致：有 `image`，没有 `images`。
    func open(_ numbers: [Int]) async throws -> SupplementScreen {
        try A11yTree.enable(self)
        let main = try XCTUnwrap(numbers.first)
        let flow = try makeFlow()
        var seed = try SeedSample.seed(["image": url(main)])
        seed["images"] = numbers.count > 1 ? rows(numbers) : nil
        let detail = try await flow.open(seed)
        let screen = try SupplementScreen(flow: flow, detail: detail, seed: seed)
        // 后登记的先执行：先拆页面，再由 makeFlow 登记的清理放行挂起请求、删存储。
        addTeardownBlock { @MainActor in await screen.close() }
        try await screen.element("product.buy")
        return screen
    }

    /// 送入一张只改图片（及 `changes`）的卡，并留出界面提交与系统转场的时间。
    func update(
        _ screen: SupplementScreen, main: Int = 1, images: [Int], changes: [String: Any] = [:]
    ) async {
        let patch: [String: Any] = ["image": url(main), "images": rows(images)]
        screen.detail.page.controller.updateProduct { $0.merging(patch) { $1 }.merging(changes) { $1 } }
        await screen.canvas.pump(1.2)
    }

    func openViewer(
        _ screen: SupplementScreen, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> UIViewController {
        try await screen.tap(Self.loaded, file: file, line: line)
        try await screen.element(Self.viewerClose, file: file, line: line)
        await screen.canvas.pump(0.8)
        XCTAssertTrue(screen.detail.page.presentingProductSheet, "前提：大图已登记互斥", file: file, line: line)
        return try XCTUnwrap(screen.cover, "前提：大图已打开", file: file, line: line)
    }

    func closeViewer(
        _ screen: SupplementScreen, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await screen.tap(Self.viewerClose, file: file, line: line)
        await assertViewerGone(screen, file: file, line: line)
    }

    func next(
        _ id: String, in screen: SupplementScreen, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let counter = try await screen.element(id, file: file, line: line)
        XCTAssertTrue(counter.traits.contains(.adjustable), "\(id) 应能换图", file: file, line: line)
        counter.object.accessibilityIncrement()
        await screen.canvas.pump(0.6)
    }

    /// 还是原来那一次呈现。关掉再自动打开会换成另一个控制器。
    func assertViewerKept(
        _ cover: UIViewController, in screen: SupplementScreen, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let current = try XCTUnwrap(screen.cover, "只在末尾新增图片，大图不能自己退出", file: file, line: line)
        XCTAssertTrue(current === cover, "大图不能关掉重开", file: file, line: line)
        XCTAssertFalse(current.isBeingDismissed, "大图不能正在退出", file: file, line: line)
        XCTAssertNotNil(A11yTree.node(Self.viewer, in: screen.canvas.window), "大图内容应在", file: file, line: line)
    }

    func assertViewerGone(
        _ screen: SupplementScreen, file: StaticString = #filePath, line: UInt = #line
    ) async {
        let gone = await screen.canvas.wait { nodes in
            !screen.presented && !nodes.contains { $0.id == Self.viewer }
        }
        XCTAssertTrue(gone, "大图应退出", file: file, line: line)
        XCTAssertFalse(screen.detail.page.presentingProductSheet, "互斥应一起解除", file: file, line: line)
    }

    func assertPosition(
        _ id: String, _ index: Int, of total: Int, in screen: SupplementScreen,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        let accepted = ["\(index)/\(total)", "第 \(index) 张，共 \(total) 张"]
        let matched = await screen.canvas.wait { _ in
            screen.elements.contains { $0.id == id && (accepted.contains($0.label) || accepted.contains($0.value)) }
        }
        XCTAssertTrue(matched, "\(id) 应为 \(accepted)\n\(A11yTree.dump(screen.elements))", file: file, line: line)
    }

    /// 屏上真的画出第 `number` 张测试图。大图开着时看屏幕中心，否则看页内主图中心。
    func assertPicture(
        _ number: Int, in screen: SupplementScreen, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let bounds = screen.canvas.window.bounds
        var center = CGPoint(x: bounds.midX, y: bounds.midY)
        if !screen.presented {
            let frame = try await screen.element(Self.loaded, file: file, line: line).frame
            center = CGPoint(x: frame.midX, y: frame.midY)
        }
        let expected = ProductGalleryImages.colors[number - 1]
        let drawn = await screen.canvas.wait { _ in
            ProductVisualPixels(ProductVisualRender.image(screen.canvas.window)).color(at: center)
                .near(expected, tolerance: 24)
        }
        XCTAssertTrue(drawn, "屏上应是测试图 \(number)", file: file, line: line)
    }

    /// 请求停下来后，图片请求恰好是这几张（含次数）。
    func assertRequests(
        _ numbers: [Int], _ why: String, file: StaticString = #filePath, line: UInt = #line
    ) async {
        try? await Task.sleep(for: .milliseconds(800))
        let names = ProductGalleryImages.requested.compactMap { URL(string: $0)?.lastPathComponent }.sorted()
        XCTAssertEqual(names, numbers.map { "\($0).png" }.sorted(), why, file: file, line: line)
    }

    /// 大图开着：读屏到不了购买，购买意图也不发请求。
    func assertPurchaseBlocked(
        _ screen: SupplementScreen, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        XCTAssertTrue(screen.detail.page.presentingProductSheet, "大图开着，互斥应在", file: file, line: line)
        XCTAssertFalse(screen.elements.contains { $0.id == "product.buy" }, "读屏不能到背景", file: file, line: line)
        try screen.detail.page.onBuyIntent(screen.detail.card(file: file, line: line))
        await authResetDrain()
        XCTAssertEqual(screen.flow.opens.count, 0, "大图开着不能购买", file: file, line: line)
        XCTAssertEqual(try screen.detail.purchase().state.phase, .idle, file: file, line: line)
    }

    /// 点购买恰好发出一次请求，仍用识别卡的链接。
    func assertPurchaseWorks(
        _ screen: SupplementScreen, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await screen.tap("product.buy", file: file, line: line)
        _ = try await screen.flow.heldOpen(file: file, line: line)
        XCTAssertEqual(screen.flow.opens.map(\.path), ["/v1/links/\(SeedSample.link)/open"], file: file, line: line)
    }

    /// 在大图第 2 张时换内容：退出大图、回到第 1 张，第 2 张画的是新内容，页面能继续购买。
    func assertReset(
        _ screen: SupplementScreen, main: Int = 1, to images: [Int], secondPicture: Int,
        changes: [String: Any] = [:], buys: Bool = true, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await assertPicture(1, in: screen, file: file, line: line)
        _ = try await openViewer(screen, file: file, line: line)
        try await next(Self.viewerPosition, in: screen, file: file, line: line)
        try await assertPicture(2, in: screen, file: file, line: line)

        await update(screen, main: main, images: images, changes: changes)
        await assertViewerGone(screen, file: file, line: line)
        await assertPosition(Self.position, 1, of: images.count, in: screen, file: file, line: line)
        try await assertPicture(main, in: screen, file: file, line: line)
        try await next(Self.position, in: screen, file: file, line: line)
        await assertPosition(Self.position, 2, of: images.count, in: screen, file: file, line: line)
        try await assertPicture(secondPicture, in: screen, file: file, line: line)
        if buys {
            try await assertPurchaseWorks(screen, file: file, line: line)
        } else {
            try await screen.element("product.buy", file: file, line: line)
        }
    }
}
