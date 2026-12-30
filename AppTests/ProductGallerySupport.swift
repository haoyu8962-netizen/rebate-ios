@testable import Couli
import DesignSystem
import Foundation
import ObjectiveC
import UIKit
import XCTest

/// 商品图廊的测试图：只拦 `img.example.test/product-gallery/…`（不论 http 还是 https，误发也不会出网）。
/// 每张图是一块纯色，序号取自文件名，截图能认出屏上是哪一张。可以指定某张取不到（404）或一直不回答。
final class ProductGalleryImages: URLProtocol, @unchecked Sendable {
    /// 第 n 张图的颜色（两两至少有一个通道相差 48 以上）。
    static let colors: [ProductVisualPixels.RGB] = [
        .init(red: 220, green: 40, blue: 40), .init(red: 40, green: 160, blue: 60),
        .init(red: 40, green: 80, blue: 220), .init(red: 230, green: 200, blue: 30),
        .init(red: 170, green: 50, blue: 200), .init(red: 30, green: 190, blue: 200),
        .init(red: 240, green: 130, blue: 30), .init(red: 120, green: 70, blue: 30),
        .init(red: 240, green: 120, blue: 180), .init(red: 0, green: 60, blue: 60),
    ]

    private static let lock = NSLock()
    private nonisolated(unsafe) static var log: [String] = []
    private nonisolated(unsafe) static var broken: Set<String> = []
    private nonisolated(unsafe) static var held: Set<String> = []

    static func install() {
        lock.withLock {
            log = []
            broken = []
            held = []
        }
        URLProtocol.registerClass(ProductGalleryImages.self)
    }

    static func uninstall() {
        URLProtocol.unregisterClass(ProductGalleryImages.self)
    }

    /// 已发出的图片请求（发起时就记，原样地址）。
    static var requested: [String] {
        lock.withLock { log }
    }

    static func setBroken(_ urls: Set<String>) {
        lock.withLock { broken = urls }
    }

    static func setHeld(_ urls: Set<String>) {
        lock.withLock { held = urls }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == ProductVisualCards.imageHost
            && request.url?.path.hasPrefix("/product-gallery/") == true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    private static func picture(_ url: URL) -> Data {
        let number = Int(url.deletingPathExtension().lastPathComponent) ?? 0
        let color = colors.indices.contains(number - 1) ? colors[number - 1] : .init(red: 0, green: 0, blue: 0)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 300, height: 300)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor(red: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255,
                    blue: CGFloat(color.blue) / 255, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    override func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let state = Self.lock.withLock {
            Self.log.append(url.absoluteString)
            return (failed: Self.broken.contains(url.absoluteString), held: Self.held.contains(url.absoluteString))
        }
        guard !state.held else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { [self] in
            let response = HTTPURLResponse(
                url: url, statusCode: state.failed ? 404 : 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": state.failed ? "text/plain" : "image/png"]
            )
            client?.urlProtocol(self, didReceive: response ?? URLResponse(), cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: state.failed ? Data() : Self.picture(url))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

/// 记下并拦住 `UIApplication.open`（购买外跳、系统浏览器都经它），测试里不会真的离开 App。
enum ProductExternalOpenTap {
    private typealias Completion = @convention(block) (Bool) -> Void
    private typealias OpenBlock = @convention(block) (AnyObject, NSURL, NSDictionary, Completion?) -> Void

    private struct Patch {
        let method: Method
        let original: IMP
        let replacement: IMP
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var opened: [String] = []
    private nonisolated(unsafe) static var saved: Patch?

    static var urls: [String] {
        lock.withLock { opened }
    }

    /// 装上并自检：自检的地址必须被记下，否则「没有外跳」的结论不成立。
    @MainActor
    static func install(file: StaticString = #filePath, line: UInt = #line) throws {
        uninstall()
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        let method = try XCTUnwrap(class_getInstanceMethod(UIApplication.self, selector), file: file, line: line)
        let block: OpenBlock = { _, url, _, completion in
            lock.withLock { opened.append(url.absoluteString ?? "") }
            completion?(false)
        }
        let replacement = imp_implementationWithBlock(block)
        let original = method_setImplementation(method, replacement)
        lock.withLock { saved = Patch(method: method, original: original, replacement: replacement) }
        let probe = try XCTUnwrap(URL(string: "https://example.invalid/tap-selftest"), file: file, line: line)
        UIApplication.shared.open(probe, options: [:], completionHandler: nil)
        XCTAssertEqual(urls, [probe.absoluteString], "测试设施：外跳拦截没有装上", file: file, line: line)
        lock.withLock { opened = [] }
    }

    static func uninstall() {
        lock.withLock {
            if let saved {
                method_setImplementation(saved.method, saved.original)
                imp_removeBlock(saved.replacement)
            }
            saved = nil
            opened = []
        }
    }
}

/// 图廊用例底座：真实 App 组装的详情页（`ProductVisualHost`），getProduct 回契约形状的 `image` + `images: [{url}]`。
@MainActor
class ProductGalleryTestCase: ProductVisualTestCase {
    static let position = "product.gallery.position"
    static let retry = "product.gallery.retry"
    static let viewer = "product.gallery.viewer"
    static let viewerClose = "product.gallery.close"
    static let viewerPosition = "product.gallery.viewer.position"
    static let viewerRetry = "product.gallery.viewer.retry"
    static let caption = "product.gallery.caption"

    /// 每条用例一组新地址，不受任何图片缓存影响。
    private let run = UUID().uuidString
    private var openedRequests: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        ProductGalleryImages.install()
    }

    override func tearDown() async throws {
        ProductExternalOpenTap.uninstall()
        try await super.tearDown()
        ProductGalleryImages.uninstall()
    }

    func url(_ number: Int, scheme: String = "https") -> String {
        "\(scheme)://\(ProductVisualCards.imageHost)/product-gallery/\(run)/\(number).png?size=origin"
    }

    /// 契约 ShareImage 的形状。
    func items(_ numbers: [Int]) -> [Any] {
        numbers.map { ["url": url($0)] }
    }

    /// 建页面但不挂窗口。
    func makeHost(card: [String: Any]) throws -> ProductVisualHost {
        XCTAssertNil(host, "一条用例只建一个页面")
        try A11yTree.enable(self)
        try ProductExternalOpenTap.install()
        suiteName = "product-gallery-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let page = try ProductVisualHost(suiteName: suiteName, defaults: defaults, card: card)
        host = page
        return page
    }

    /// 打开详情，等到内容出来。`images` 为 nil 时回包里没有这个字段。
    func openGallery(image: Any, images: [Any]?, file: StaticString = #filePath,
                     line: UInt = #line) async throws -> ProductVisualHost {
        var card = try ProductVisualCards.screenshotCard("tb_coupon_range")
        card["image"] = image
        card["images"] = images
        let page = try makeHost(card: card)
        await page.show()
        let shown = await settle { self.visible(page).contains { $0.id == "product.buy" } }
        XCTAssertTrue(shown, "前提：详情内容已显示", file: file, line: line)
        openedRequests = Self.productRequests()
        XCTAssertEqual(openedRequests.count, 1, "前提：只取过一次商品", file: file, line: line)
        return page
    }

    // MARK: - 取样

    func settle(_ seconds: Double = 6, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(seconds))
        while clock.now < end {
            host?.window?.layoutIfNeeded()
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    /// 图片请求停下来（0.6 秒内没有新请求）后的全部请求。
    func settledRequests() async -> [String] {
        var last = ProductGalleryImages.requested
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(600))
            let now = ProductGalleryImages.requested
            if now == last {
                break
            }
            last = now
        }
        return last
    }

    /// 中心点在屏内的节点（左右翻页时相邻页可能也在树里）。
    func visible(_ page: ProductVisualHost) -> [A11yNode] {
        guard let window = page.window else { return [] }
        return A11yTree.nodes(window).filter {
            !$0.frame.isEmpty && window.bounds.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
    }

    func node(_ id: String, on page: ProductVisualHost) -> A11yNode? {
        visible(page).first { $0.id == id }
    }

    /// 屏上的主图（沿用标识 `product.image.<阶段>`）。
    func hero(_ page: ProductVisualHost, _ phase: ProductImagePhase, file: StaticString = #filePath,
              line: UInt = #line) async throws -> A11yNode {
        let id = "product.image.\(phase.rawValue)"
        let ready = await settle { self.heroes(page).map(\.id) == [id] }
        XCTAssertTrue(ready, "屏上应只有一张主图且为 \(id)\n\(A11yTree.dump(visible(page)))", file: file, line: line)
        return try XCTUnwrap(heroes(page).first, file: file, line: line)
    }

    private func heroes(_ page: ProductVisualHost) -> [A11yNode] {
        visible(page).filter { $0.isElement && $0.id.hasPrefix("product.image.") }
    }

    var viewerShown: Bool {
        host?.window.map { A11yTree.node(Self.viewer, in: $0) != nil } ?? false
    }

    /// 截图里某点的颜色是不是第 `number` 张图。
    private func shows(_ number: Int, at point: CGPoint, on page: ProductVisualHost) -> Bool {
        guard let image = page.render() else { return false }
        return ProductVisualPixels(image).color(at: point)
            .near(ProductGalleryImages.colors[number - 1], tolerance: 24)
    }

    // MARK: - 断言

    private func assertPosition(_ id: String, _ place: (index: Int, total: Int), on page: ProductVisualHost,
                                file: StaticString, line: UInt) async {
        let accepted = ["\(place.index)/\(place.total)", "第 \(place.index) 张，共 \(place.total) 张"]
        let matched = await settle {
            guard let node = self.node(id, on: page) else { return false }
            return accepted.contains(node.label) || accepted.contains(node.value)
        }
        XCTAssertTrue(matched, "\(id) 应为 \(accepted)\n\(A11yTree.dump(visible(page)))", file: file, line: line)
    }

    /// 页内图廊：页码是 `index`/`total`，屏上画的是第 `picture` 张测试图。
    func assertGallery(_ index: Int, of total: Int, picture: Int, on page: ProductVisualHost,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        await assertPosition(Self.position, (index, total), on: page, file: file, line: line)
        let frame = try await hero(page, .loaded, file: file, line: line).frame
        let drawn = await settle { self.shows(picture, at: CGPoint(x: frame.midX, y: frame.midY), on: page) }
        XCTAssertTrue(drawn, "第 \(index) 张应画出测试图 \(picture)", file: file, line: line)
    }

    /// 大图：页码、图名（BR-TEXT 的 image.name.main / other_n）与屏上的图是同一张。
    func assertViewer(_ index: Int, of total: Int, picture: Int, on page: ProductVisualHost,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
        await assertPosition(Self.viewerPosition, (index, total), on: page, file: file, line: line)
        await assertCaption(index, on: page, file: file, line: line)
        try await assertViewerPicture(picture, on: page, file: file, line: line)
    }

    func assertCaption(_ index: Int, on page: ProductVisualHost, file: StaticString = #filePath,
                       line: UInt = #line) async {
        let name = index == 1 ? "商品主图" : "商品图 \(index)"
        let named = await settle { self.node(Self.caption, on: page)?.label == name }
        XCTAssertTrue(named, "图名应为「\(name)」，实际 \(node(Self.caption, on: page)?.label ?? "缺")",
                      file: file, line: line)
    }

    func assertViewerPicture(_ picture: Int, on page: ProductVisualHost, file: StaticString = #filePath,
                             line: UInt = #line) async throws {
        let bounds = try XCTUnwrap(page.window, file: file, line: line).bounds
        let drawn = await settle { self.shows(picture, at: CGPoint(x: bounds.midX, y: bounds.midY), on: page) }
        XCTAssertTrue(drawn, "大图应画出测试图 \(picture)", file: file, line: line)
    }

    @discardableResult
    func assertButton(_ id: String, on page: ProductVisualHost, file: StaticString = #filePath,
                      line: UInt = #line) async throws -> A11yNode {
        let shown = await settle { self.node(id, on: page) != nil }
        XCTAssertTrue(shown, "缺 \(id)\n\(A11yTree.dump(visible(page)))", file: file, line: line)
        let button = try XCTUnwrap(visible(page).first { $0.id == id && $0.isElement && $0.isButton },
                                   "\(id) 须是读屏能停留的按钮", file: file, line: line)
        XCTAssertFalse(button.label.isEmpty, "\(id) 有读屏名", file: file, line: line)
        XCTAssertFalse(button.traits.contains(.notEnabled), "\(id) 可用", file: file, line: line)
        XCTAssertGreaterThanOrEqual(button.frame.width, 44 - 0.01, "\(id) 命中宽 ≥ 44", file: file, line: line)
        XCTAssertGreaterThanOrEqual(button.frame.height, 44 - 0.01, "\(id) 命中高 ≥ 44", file: file, line: line)
        return button
    }

    /// 看图不购买、不转链、不分享、不重取商品、不换页、不离开 App。
    func assertOnlyLooked(_ page: ProductVisualHost, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Self.productRequests(), openedRequests, "看图不重取商品", file: file, line: line)
        let actions = AppStubProtocol.requests.map(\.path).filter {
            $0.hasPrefix("/v1/links") || $0.hasPrefix("/v1/shares")
        }
        XCTAssertEqual(actions, [], "看图不能触发购买或转链", file: file, line: line)
        XCTAssertEqual(ProductExternalOpenTap.urls, [], "看图不能外跳", file: file, line: line)
        XCTAssertEqual(page.fixture.routing.router.path.map(\.id), [page.destination.id], "仍在同一张详情",
                       file: file, line: line)
    }

    /// 只看不存：没有任何保存入口（可见按钮与读屏自定义操作）。
    func assertNoSave(_ page: ProductVisualHost, file: StaticString = #filePath, line: UInt = #line) {
        let names = visible(page).flatMap { node in
            [node.label] + (node.object.accessibilityCustomActions ?? []).map(\.name)
        }
        XCTAssertFalse(names.isEmpty, "前提：读得到界面文字", file: file, line: line)
        for term in ["保存", "下载", "相册"] {
            XCTAssertEqual(names.filter { $0.contains(term) }, [], "不提供「\(term)」", file: file, line: line)
        }
    }

    private static func productRequests() -> [String] {
        AppStubProtocol.requests.map(\.path).filter { $0.hasPrefix("/v1/products/") }
    }

    // MARK: - 操作

    enum Step {
        case next, previous
    }

    /// 用读屏「调整」换图。`inViewer` 时只认大图里的元素。
    func adjust(_ step: Step, inViewer: Bool = false, on page: ProductVisualHost, file: StaticString = #filePath,
                line: UInt = #line) throws {
        let candidates = visible(page).filter { node in
            guard node.isElement, node.traits.contains(.adjustable) else { return false }
            if inViewer {
                return node.inside(Self.viewer) || node.id.hasPrefix(Self.viewer) || node.id == Self.caption
            }
            return node.id.hasPrefix("product.image.") || node.id.hasPrefix("product.gallery.")
        }
        let target = try XCTUnwrap(candidates.first, "没有可用读屏调整换图的元素\n\(A11yTree.dump(visible(page)))",
                                   file: file, line: line)
        switch step {
        case .next: target.object.accessibilityIncrement()
        case .previous: target.object.accessibilityDecrement()
        }
    }

    func openViewer(on page: ProductVisualHost, file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertFalse(viewerShown, "前提：大图还没打开", file: file, line: line)
        let image = try await hero(page, .loaded, file: file, line: line)
        XCTAssertTrue(A11yTree.activate(image), "加载好的主图可以点", file: file, line: line)
        let shown = await settle { self.viewerShown }
        XCTAssertTrue(shown, "点主图应打开大图", file: file, line: line)
    }

    func closeViewer(on page: ProductVisualHost, file: StaticString = #filePath, line: UInt = #line) async throws {
        let close = try await assertButton(Self.viewerClose, on: page, file: file, line: line)
        XCTAssertTrue(A11yTree.activate(close), file: file, line: line)
        let closed = await settle {
            !self.viewerShown && page.window?.rootViewController?.presentedViewController == nil
        }
        XCTAssertTrue(closed, "关闭后大图应消失", file: file, line: line)
    }
}
