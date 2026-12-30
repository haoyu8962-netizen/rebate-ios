import Combine
@testable import Couli
import CouliNetwork
import Foundation
import Generated
import Product
import SwiftUI
import Trade
import UIKit
import XCTest

/// 经真实分享页按钮，替换网络、图片与剪贴板。在交接请求处结束，不选择任何系统分享目标。
@MainActor
final class ProductShareActionTests: XCTestCase {
    private let link = "https://example.invalid/generated"
    private let basis = "价格按单件计算，不含运费及会员价等优惠，以下单页为准"
    private var owner = RequestOwnership(account: "A", generation: 1, epoch: 0)

    private enum Event: Equatable {
        case copied(String)
        case toast(String)
        case handedOff(String)
    }

    private func page(_ result: ApiResult, platform: String = "jd") -> ProductSharePageConfig {
        let bytes = ProductVisualImages.stripes()
        let images = ShareImageStore(fetch: { _ in bytes }, decode: { UIImage(data: $0) })
        let prefix = platform == "taobao" ? "tb" : platform
        let controller = ShareController(
            request: .init(platform: platform, productKey: prefix + ":milk", itemRef: "private-ref-A"),
            api: ShareActionAPI(result: result), images: images, ownershipNow: { [weak self] in self?.owner }
        )
        return ProductSharePageConfig(controller: controller, texts: AppShareTexts(), product: nil)
    }

    private func materials() throws -> ApiResult {
        let data: [String: Any] = [
            "link_id": "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a90", "share_url": link,
            "tpwd": NSNull(), "poster_url": NSNull(), "images": [["url": "https://example.invalid/main.png"]],
            "copy": [
                "default_text": "original\n\(link)\n\(basis)", "include_default": ["title", "link_line"],
                "parts": ["title": "original", "link_line": link],
            ],
            "est_promo": ["rebate_min_fen": 110, "rebate_max_fen": 219, "rebate_basis": "normal"],
            "quoted_at": "2026-10-05T09:30:00+08:00",
        ]
        return try .success(data: JSONSerialization.data(withJSONObject: data), traceId: nil, idempotencyKey: nil)
    }

    func testProductShareAndShareHubRemainUnreleasedAndRouteDoesNotCarryPrivateData() throws {
        let spec = try XCTUnwrap(Routes.all["ProductShare"])
        XCTAssertEqual(spec.auth, "phone")
        XCTAssertEqual(spec.entries, [.inApp])
        XCTAssertEqual(Set(spec.requiredParams), ["platform", "product_key"])
        XCTAssertEqual(Set(spec.params.map(\.name)), ["platform", "product_key", "link_id"])
        XCTAssertFalse(spec.additionalParams)
        XCTAssertNil(spec.sinceIOS)
        XCTAssertNil(try XCTUnwrap(Routes.all["ShareHub"]).sinceIOS)
        XCTAssertFalse(AppShare.available(routes: Routes.all, version: "99.0.0"))
    }

    func testTextOnlyAndSelectedImageCopyAndAnnounceConfirmedTextBeforeSystemHandoff() async throws {
        try A11yTree.enable(self)
        for withImage in [false, true] {
            let config = try page(materials())
            let controller = config.controller
            let canvas = A11yCanvas(AnyView(ProductShareScreen(config: config)), height: 1400)
            defer {
                controller.leave()
                canvas.close()
            }
            let loaded = await canvas.wait { _ in controller.phase == .ready && controller.images.isLoaded(0) }
            XCTAssertTrue(loaded)
            XCTAssertEqual(controller.selection.order, [0])
            if !withImage {
                controller.toggleImage(0)
            }
            controller.beginEdit()
            controller.editBuffer = "confirmed 🍊"
            controller.finishEdit()
            let expected = "confirmed 🍊\n\(link)\n\(basis)"
            XCTAssertEqual(controller.recipientPreview?.text, expected)
            XCTAssertEqual(controller.recipientPreview?.order, withImage ? [0] : [])
            await canvas.pump()
            try await assertHandoff(config, canvas: canvas, expected: expected, withImage: withImage)
        }
    }

    func testChangingAccountDuringClipboardWriteCannotPublishTheOldHandoff() async throws {
        try A11yTree.enable(self)
        let config = try page(materials())
        let controller = config.controller
        let canvas = A11yCanvas(AnyView(ProductShareScreen(config: config)), height: 1400)
        defer {
            controller.leave()
            canvas.close()
        }
        let loaded = await canvas.wait { _ in controller.phase == .ready && controller.images.isLoaded(0) }
        XCTAssertTrue(loaded)
        let text = try XCTUnwrap(controller.recipientPreview?.text)
        var writes: [String] = []
        var published: [String] = []
        let handoff = controller.$handoff.compactMap { $0?.text }.sink { published.append($0) }
        defer { handoff.cancel() }
        config.onCopy = { [weak self] string in
            writes.append(string)
            self?.owner = RequestOwnership(account: "B", generation: 2, epoch: 0)
            return true
        }
        let button = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == "share.share" })
        XCTAssertTrue(A11yTree.activate(button))
        await canvas.pump(0.2)
        XCTAssertEqual(writes, [text])
        XCTAssertEqual(published, [], "只要曾发布过交接，系统就可能已拿到 A 的图文")
        XCTAssertNil(controller.handoff)
        XCTAssertNil(controller.recipientPreview)
        XCTAssertNil(controller.images.data(0))
        XCTAssertEqual(controller.phase, .sessionChanged)
    }

    private func assertHandoff(
        _ config: ProductSharePageConfig, canvas: A11yCanvas, expected: String, withImage: Bool
    ) async throws {
        let controller = config.controller
        let selection = controller.selection
        let key = controller.idempotencyKey
        var events: [Event] = []
        config.onCopy = { text in
            events.append(.copied(text))
            return true
        }
        let toast = config.$toast.compactMap { $0?.text }.sink { events.append(.toast($0)) }
        let handoff = controller.$handoff.compactMap { $0?.text }.sink { events.append(.handedOff($0)) }
        defer {
            toast.cancel()
            handoff.cancel()
        }
        let button = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == "share.share" })
        XCTAssertTrue(A11yTree.activate(button))
        for _ in 0..<100 where controller.handoff == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let request = try XCTUnwrap(controller.handoff)
        XCTAssertEqual(events, [.copied(expected), .toast("文案已复制，可在目标应用粘贴"), .handedOff(expected)])
        XCTAssertEqual(request.text, expected, "不附带私有报价、收益、原商品引用或旧文案")
        XCTAssertEqual(request.items.count, withImage ? 2 : 1)
        XCTAssertEqual(request.items.last as? String, expected)
        XCTAssertEqual(request.files.count, withImage ? 1 : 0)
        if withImage {
            let file = try XCTUnwrap(request.files.first)
            XCTAssertEqual(try Data(contentsOf: file), controller.images.data(0))
        }
        controller.finishHandoff(request.id, outcome: .cancelled)
        XCTAssertNil(controller.handoff)
        XCTAssertEqual(controller.selection, selection)
        XCTAssertEqual(controller.text, expected)
        XCTAssertEqual(controller.idempotencyKey, key)
        XCTAssertEqual(events.count, 3, "取消系统面板不再提示或复制")
    }

    func testShareFailureActionsFollowTheReasonAndNeverOfferAPurchase() async throws {
        try A11yTree.enable(self)
        for code in [30101, 30102, 30111] {
            try await assertFailure(code, actions: ["去授权", "返回商品"])
        }
        for code in [30101, 30102] {
            try await assertFailure(code, reason: "auth_unavailable", actions: ["知道了"])
        }
        try await assertFailure(30153, actions: ["联系客服", "返回商品"])
        try await assertFailure(50303, actions: ["重试"])
    }

    private func assertFailure(_ code: Int, reason: String? = nil, actions: Set<String>) async throws {
        let platform = code == 30111 ? "pdd" : "taobao"
        let data = try failureData(code, reason: reason)
        let config = page(.failure(code: code, msg: "", data: data, traceId: nil,
                                   effect: ErrorEffect(code: code, kind: .toast), idempotencyKey: nil),
                          platform: platform)
        let controller = config.controller
        defer { controller.leave() }
        // 先让请求结算，再挂载失败页，避免依赖某一帧的临时弹窗。
        controller.start()
        for _ in 0..<100 where controller.phase == .generating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard case .failed = controller.phase else { return XCTFail("未得到生成失败页 \(code)") }
        let canvas = A11yCanvas(AnyView(ProductShareScreen(config: config)))
        defer { canvas.close() }
        await canvas.pump()
        let nodes = A11yTree.elements(canvas.root)
        let key = code == 50303 ? "share.generate_failed" : "error.\(code)" + (reason.map { "." + $0 } ?? "")
        let message = try XCTUnwrap(DefaultTexts.text(key))
        XCTAssertTrue(nodes.contains { $0.label.contains(message) }, "\(key) \(A11yTree.dump(nodes))")
        XCTAssertEqual(Set(nodes.filter(\.isButton).map(\.label)), actions, key)
        XCTAssertNil(controller.materials)
        XCTAssertNil(controller.recipient)
        if actions.contains("返回商品") || actions == ["知道了"] {
            let label = actions.contains("返回商品") ? "返回商品" : "知道了"
            var backs = 0
            config.onBack = { backs += 1 }
            guard let back = nodes.first(where: { $0.isButton && $0.label == label }) else {
                return XCTFail("\(key) 缺少【\(label)】")
            }
            XCTAssertTrue(A11yTree.activate(back))
            await canvas.pump(0.1)
            XCTAssertEqual(backs, 1, key)
        }
    }

    private func failureData(_ code: Int, reason: String?) throws -> Data {
        let data: [String: Any] = if let reason {
            ["reason": reason]
        } else if code == 30101 || code == 30102 {
            ["auth_url": "https://oauth.example.invalid/?state=abc", "state": "abc",
             "auth_methods": ["web_code"]]
        } else if code == 30111 {
            ["auth_jump": [
                "primary": ["type": "universal_link", "value": "https://auth.example.invalid/pdd"],
                "fallbacks": [], "expire_at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(900)),
            ]]
        } else {
            [:]
        }
        return try JSONSerialization.data(withJSONObject: data)
    }
}

private final class ShareActionAPI: TradeApi {
    let result: ApiResult

    init(result: ApiResult) {
        self.result = result
    }

    func send(_ call: ApiCall, isValid _: @escaping @Sendable () -> Bool) async -> ApiResult {
        XCTAssertEqual(call.operationId, "createShare")
        return result
    }

    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, expected: RequestOwnership?
    ) async -> ApiResult {
        XCTAssertEqual(expected, RequestOwnership(account: "A", generation: 1, epoch: 0))
        return await send(call, isValid: isValid)
    }
}
