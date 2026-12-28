@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

/// 只用 OrderVisualStub、独立偏好和合成订单。保留生产路由、解码、金额开关、测量与读屏树。
@MainActor
class OrderAmountDisplayCase: OrderVisualTestCase {
    struct Frame {
        let nodes: [A11yNode]
        let stops: [String]
        let image: UIImage
        let pixels: ProductVisualPixels
    }

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    func row(_ status: String, id: String, share: Bool = false) throws -> [String: Any] {
        let page = try OrderVisualData.statusPage(status)
        var order = try XCTUnwrap(OrderVisualData.items(page).first)
        order["order_id"] = id
        order["title"] = "本机夹具\(id)号杯"
        order["image_url"] = NSNull()
        let tail = try XCTUnwrap(Int(id))
        if share {
            order.removeValue(forKey: "order_no")
            order["masked_order_no"] = "7136****\(tail)"
        } else {
            order.removeValue(forKey: "masked_order_no")
            order["order_no"] = "37412345678901234\(tail)"
        }
        // OrderSummary 没有这两个字段。既不填 0，也不从详情假借。
        order.removeValue(forKey: "actual_fen")
        order.removeValue(forKey: "clawback_fen")
        return order
    }

    func list(_ rows: [[String: Any]], share: Bool = false, hidden: Bool = false,
              evidence: String? = nil) async throws -> Frame {
        let scope = share ? "share" : "self"
        let data: [String: Any] = [
            "items": rows, "next_cursor": NSNull(), "earliest_visible_date": NSNull(), "claim_entry_pinned": false,
        ]
        let decoded = try XCTUnwrap(OrderJSON.listData(data))
        XCTAssertEqual(decoded.dropped, 0)
        XCTAssertTrue(decoded.items.allSatisfy { $0.isShare == share })
        let last = try XCTUnwrap(decoded.items.last?.orderId)
        let script = OrderVisualStub.Script(pages: [scope: .data(data)])
        let (page, image) = try await openList(script, scope: scope, canvas: .init(height: 1600), hidden: hidden,
                                               waitFor: "order.card." + last, images: [])
        return try capture(page, image: image, evidence: evidence)
    }

    func detail(_ source: String, hidden: Bool = false, evidence: String? = nil,
                edit: (inout [String: Any]) -> Void = { _ in }) async throws -> Frame {
        var data = try OrderVisualData.detail(source)
        data["image_url"] = NSNull()
        edit(&data)
        XCTAssertNotNil(OrderJSON.detail(data))
        let (page, image) = try await openDetail(data, canvas: .init(height: 1500), hidden: hidden)
        return try capture(page, image: image, evidence: evidence)
    }

    private func capture(_ page: OrderVisualHost, image: UIImage, evidence: String?) throws -> Frame {
        let window = try XCTUnwrap(page.window)
        let nodes = A11yTree.elements(window)
        let stops = A11yTree.stops(window).compactMap(\.accessibilityLabel)
        XCTAssertFalse(stops.isEmpty)
        if let evidence {
            let shot = XCTAttachment(image: image, quality: .original)
            shot.name = evidence
            shot.lifetime = .keepAlways
            add(shot)
            let tree = XCTAttachment(string: stops.joined(separator: "\n") + "\n\n" + A11yTree.dump(nodes))
            tree.name = evidence + "-a11y"
            tree.lifetime = .keepAlways
            add(tree)
        }
        return Frame(nodes: nodes, stops: stops, image: image, pixels: ProductVisualPixels(image))
    }

    func summary(_ scene: Frame, id: String, share: Bool = false) throws -> A11yNode {
        let card = "order.card." + id
        let inside = scene.nodes.filter { $0.inside(card) && $0.id == (share ? "order.maskedNumber" : "order.number") }
        let node = try XCTUnwrap(inside.count == 1 ? inside.first : nil, A11yTree.dump(scene.nodes))
        XCTAssertTrue(node.isButton)
        XCTAssertTrue(node.label.contains("本机夹具\(id)号杯"))
        XCTAssertTrue(scene.stops.contains(node.label))
        XCTAssertNotNil(host?.probes[card + ".title"])
        XCTAssertNotNil(host?.probes[card + ".number"])
        let state = try record(card + ".status.label").text
        XCTAssertFalse(state.isEmpty)
        XCTAssertTrue(node.label.contains(state))
        let copy = (node.object.accessibilityCustomActions ?? []).filter { $0.name.hasPrefix("复制订单号") }
        XCTAssertEqual(copy.count, share ? 0 : 1)
        if share {
            XCTAssertEqual(try record(card + ".number").text, "7136****" + id)
            XCTAssertFalse(node.label.contains("37412345678901234"))
        } else {
            XCTAssertTrue(node.label.contains("37412345678901234" + id))
        }
        return node
    }

    func assertValue(_ key: String, label: String, value: String, scene: Frame,
                     summary: A11yNode? = nil) throws {
        let amount = try record(key)
        XCTAssertEqual(amount.text, value, key)
        XCTAssertEqual(try record(key + ".label").text, label, key)
        let card = summary.flatMap { $0.containers.last { $0.hasPrefix("order.card.") } } ?? "orderDetail.statusCard"
        assertInside(amount.rect, try rect(card), key)
        checkInk(amount.rect, scene: scene, context: key)
        let spoken: String = switch value {
        case "—": "暂时取不到"
        case "****": "金额已隐藏"
        default: value
        }
        let labels = summary.map { [$0.label] } ?? scene.nodes.filter { $0.inside("order.amounts") }.map(\.label)
        let hits = labels.filter { normalized($0).contains(label + spoken) }
        XCTAssertEqual(hits.count, 1, "\(key) 的读屏应给出标签与值，实际 \(labels)")
        XCTAssertTrue(hits.allSatisfy { scene.stops.contains($0) })
        XCTAssertFalse(labels.contains { $0.contains("—") || $0.contains("****") })
    }

    func normalized(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace && !"，,：:".contains($0) })
    }

    func checkInk(_ rect: CGRect, scene: Frame, context: String) {
        XCTAssertFalse(rect.isEmpty, context)
        assertInside(rect, CGRect(origin: .zero, size: scene.image.size), context)
        guard !rect.isEmpty else { return }
        let ink = scene.pixels.count(in: rect) { min($0.red, $0.green, $0.blue) < 175 }
        XCTAssertGreaterThan(ink, 0, "\(context) 有测量但稳定画面未画出")
    }

    func noFailure(_ scene: Frame) {
        XCTAssertFalse(scene.stops.contains { $0.contains("加载失败") || $0 == "重试" })
    }

    func noMissing(_ scene: Frame) {
        noFailure(scene)
        XCTAssertFalse(scene.stops.contains { $0.contains("暂时取不到") || $0.contains("—") })
        XCTAssertFalse(host?.probes.records.values.contains { $0.text == "—" } == true)
    }

    func failure(_ scene: Frame, container: String, card: String) throws {
        let body = scene.nodes.filter { $0.inside(container) }
        let spoken = body.map(\.label).joined(separator: " ")
        XCTAssertTrue(spoken.contains("加载失败"), spoken)
        XCTAssertTrue(spoken.contains("内容没有加载出来，请重试"), spoken)
        XCTAssertFalse(spoken.contains("暂时取不到") || spoken.contains("金额已隐藏") || spoken.contains("¥"))
        let retries = body.filter { $0.isButton && $0.label == "重试" }
        let retry = try XCTUnwrap(retries.count == 1 ? retries.first : nil, A11yTree.dump(body))
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        XCTAssertEqual(scene.stops.filter { $0 == "重试" }.count, 1)
        XCTAssertTrue(scene.stops.contains { $0.contains("加载失败") })
        let bounds = try rect(card)
        assertInside(retry.frame, bounds, "重试按钮属于该笔订单的金额区")
        checkInk(retry.frame, scene: scene, context: "独立重试")
        for node in body where node.label.contains("加载失败") {
            checkInk(node.frame, scene: scene, context: "局部错误说明")
        }
        // 这里只核对可访问、可操作的独立按钮，不触发复制、重试或任何资金操作。
    }
}
