@testable import Couli
import DesignSystem
import Foundation
import UIKit
import XCTest

/// 商品详情的多图与大图（app-product-detail.md §2「主图」；契约 ProductCard.images，BR-TEXT 的 image.*）。
/// 手指横滑在进程内模拟不了，这里用读屏「调整」换图；横滑须另在设备上核对。
@MainActor
final class ProductGalleryTests: ProductGalleryTestCase {
    // MARK: - 取图与顺序

    func testMainImageFirstThenDeduplicatedAndCutToNineInOrder() async throws {
        // 重复项和坏地址夹在前面：先去重再截到 9 张，第 9 张才会是图 9。
        let unusable: [Any] = [["url": ""], ["url": NSNull()], [String: Any](), ["url": url(1, scheme: "http")]]
        let images = items([1, 2, 2]) + unusable + items([3, 1, 4, 5, 6, 7, 8, 9, 10])
        let page = try await openGallery(image: url(1), images: images)
        for index in 1...9 {
            try await assertGallery(index, of: 9, picture: index, on: page)
            if index < 9 {
                try adjust(.next, on: page)
            }
        }
        try adjust(.previous, on: page)
        try await assertGallery(8, of: 9, picture: 8, on: page)
        let requested = await settledRequests()
        XCTAssertEqual(Set(requested), Set((1...9).map { url($0) }), "只取这 9 张，地址原样；第 10 张和坏地址不请求")
        assertOnlyLooked(page)
    }

    func testMainImageLeadsEvenWhenTheListPutsItLater() async throws {
        let page = try await openGallery(image: url(1), images: items([2, 1, 3]))
        for (offset, picture) in [1, 2, 3].enumerated() {
            try await assertGallery(offset + 1, of: 3, picture: picture, on: page)
            if offset < 2 {
                try adjust(.next, on: page)
            }
        }
        assertOnlyLooked(page)
    }

    func testListIsUsedWhenMainImageIsNull() async throws {
        let page = try await openGallery(image: NSNull(), images: items([2, 3]))
        try await assertGallery(1, of: 2, picture: 2, on: page)
        try adjust(.next, on: page)
        try await assertGallery(2, of: 2, picture: 3, on: page)
    }

    /// 回包没有 images（只有主图）：照旧显示一张，不显示页码。
    func testSingleImageHasNoPositionAndStillOpens() async throws {
        let page = try await openGallery(image: url(1), images: nil)
        let image = try await hero(page, .loaded)
        XCTAssertTrue(image.label.contains("商品图片，"), image.label)
        XCTAssertNil(node(Self.position, on: page), "单张图不显示页码")
        try await openViewer(on: page)
        await assertCaption(1, on: page)
        try await assertViewerPicture(1, on: page)
        try await closeViewer(on: page)
        XCTAssertNil(node(Self.position, on: page))
        assertOnlyLooked(page)
    }

    func testNoUsableAddressRequestsNothingAndCannotOpen() async throws {
        let images: [Any] = [["url": ""], ["url": NSNull()], [String: Any](), ["url": "not a url"],
                             ["url": url(3, scheme: "http")]]
        let page = try await openGallery(image: url(2, scheme: "http"), images: images)
        let placeholder = try await hero(page, .none)
        XCTAssertNil(node(Self.position, on: page), "没有图不显示页码")
        XCTAssertNil(node(Self.retry, on: page), "没有地址就没有可重试的图")
        _ = A11yTree.activate(placeholder)
        let opened = await settle(1) { self.viewerShown }
        XCTAssertFalse(opened, "没有图不能打开大图")
        let requested = await settledRequests()
        XCTAssertEqual(requested, [], "没有可用地址不发请求")
        try await assertButton("product.buy", on: page)
        assertOnlyLooked(page)
    }

    // MARK: - 大图

    func testViewerOpensAtCurrentImageKeepsOrderAndReturnsToTheLastViewed() async throws {
        let page = try await openGallery(image: url(1), images: items([1, 2, 3, 4]))
        try await assertGallery(1, of: 4, picture: 1, on: page)
        try adjust(.next, on: page)
        try await assertGallery(2, of: 4, picture: 2, on: page)
        assertNoSave(page)

        try await openViewer(on: page)
        try await assertViewer(2, of: 4, picture: 2, on: page)
        try assertBackgroundUnreachable(page)
        assertNoSave(page)
        try adjust(.next, inViewer: true, on: page)
        try await assertViewer(3, of: 4, picture: 3, on: page)
        try adjust(.next, inViewer: true, on: page)
        try await assertViewer(4, of: 4, picture: 4, on: page)
        try adjust(.previous, inViewer: true, on: page)
        try await assertViewer(3, of: 4, picture: 3, on: page)

        try await closeViewer(on: page)
        try await assertGallery(3, of: 4, picture: 3, on: page)
        // 再打开仍是刚看的那一张
        try await openViewer(on: page)
        try await assertViewer(3, of: 4, picture: 3, on: page)
        try await closeViewer(on: page)
        try await assertButton("product.buy", on: page)
        assertOnlyLooked(page)
    }

    func testImageStillLoadingDoesNotOpenViewer() async throws {
        ProductGalleryImages.setHeld([url(1)])
        let page = try await openGallery(image: url(1), images: items([1, 2]))
        let loading = try await hero(page, .loading)
        XCTAssertNil(node(Self.retry, on: page), "加载中不是失败")
        _ = A11yTree.activate(loading)
        let opened = await settle(1) { self.viewerShown }
        XCTAssertFalse(opened, "没加载好的图不打开大图")
        assertOnlyLooked(page)
    }

    // MARK: - 失败与重试

    func testFailedCellRetriesOnlyItself() async throws {
        ProductGalleryImages.setBroken([url(1)])
        let page = try await openGallery(image: url(1), images: items([1, 2, 3]))
        _ = try await hero(page, .failed)
        XCTAssertNotNil(node(Self.position, on: page), "一张失败不影响页码")
        XCTAssertNotNil(node("product.title", on: page), "一张失败不影响标题")
        try await assertButton("product.buy", on: page)

        // 还是取不到：重取了这一张，仍可再试
        try await retry(Self.retry, picture: 1, on: page)
        _ = try await hero(page, .failed)

        ProductGalleryImages.setBroken([])
        try await retry(Self.retry, picture: 1, on: page)
        try await assertGallery(1, of: 3, picture: 1, on: page)
        XCTAssertNil(node(Self.retry, on: page), "加载成功后不再显示重试")
        XCTAssertFalse(viewerShown, "重试不打开大图")
        try adjust(.next, on: page)
        try await assertGallery(2, of: 3, picture: 2, on: page)
        assertOnlyLooked(page)
    }

    func testFailedImageInViewerRetriesOnlyItself() async throws {
        ProductGalleryImages.setBroken([url(2)])
        let page = try await openGallery(image: url(1), images: items([1, 2, 3]))
        try await assertGallery(1, of: 3, picture: 1, on: page)
        try await openViewer(on: page)
        try await assertViewer(1, of: 3, picture: 1, on: page)
        XCTAssertNil(node(Self.viewerRetry, on: page), "加载好的图没有重试")

        try adjust(.next, inViewer: true, on: page)
        await assertCaption(2, on: page)
        ProductGalleryImages.setBroken([])
        try await retry(Self.viewerRetry, picture: 2, on: page)
        try await assertViewer(2, of: 3, picture: 2, on: page)
        XCTAssertNil(node(Self.viewerRetry, on: page), "加载成功后不再显示重试")
        try await closeViewer(on: page)
        assertOnlyLooked(page)
    }

    // MARK: - 判据

    /// 点重试：这张图重新请求，别的图不重取。
    private func retry(_ id: String, picture: Int, on page: ProductVisualHost, file: StaticString = #filePath,
                       line: UInt = #line) async throws {
        let button = try await assertButton(id, on: page, file: file, line: line)
        XCTAssertTrue(visible(page).contains { $0.label.contains("图片加载失败") }, "说明图片没加载出来",
                      file: file, line: line)
        let target = url(picture)
        let before = await settledRequests()
        XCTAssertTrue(before.contains(target), "前提：请求过这张图", file: file, line: line)
        XCTAssertTrue(A11yTree.activate(button), file: file, line: line)
        let again = await settle {
            ProductGalleryImages.requested.count { $0 == target } > before.count { $0 == target }
        }
        XCTAssertTrue(again, "重试应重新请求这张图", file: file, line: line)
        let after = await settledRequests()
        XCTAssertEqual(after.filter { $0 != target }, before.filter { $0 != target }, "重试不重取别的图",
                       file: file, line: line)
    }

    /// 大图打开时读屏走不到下面的详情：要么不在树里，要么大图声明为模态。
    private func assertBackgroundUnreachable(_ page: ProductVisualHost, file: StaticString = #filePath,
                                             line: UInt = #line) throws {
        let window = try XCTUnwrap(page.window, file: file, line: line)
        let modal = A11yTree.nodes(window).contains {
            ($0.id == Self.viewer || $0.inside(Self.viewer)) && $0.object.accessibilityViewIsModal
        }
        let ids = Set(A11yTree.elements(window).map(\.id))
        let behind = ids.intersection(["product.buy", "product.askAI", "product.coupon", "product.rebateInfo"])
        XCTAssertTrue(modal || behind.isEmpty, "大图下面仍能读到 \(behind.sorted())", file: file, line: line)
    }
}
