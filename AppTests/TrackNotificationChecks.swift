@testable import Couli
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

extension TrackNotificationFixture {
    var elements: [A11yNode] {
        A11yTree.elements(canvas.root)
    }

    /// 先按卡片和请求是否稳定等待，不把“只有一条通知”作为就绪条件。
    func check(_ platforms: [String], notification: String?,
               file: StaticString = #filePath, line: UInt = #line) async throws {
        let service = slot ?? orders
        let ready = await canvas.wait { nodes in
            service.inFlight == 0 && service.state.busy.isEmpty && service.state.cards.map(\.platform) == platforms &&
                nodes.filter { $0.id == "pendingTrack.close" && $0.isButton && $0.isElement }.count == platforms.count
        }
        XCTAssertTrue(ready, A11yTree.dump(elements), file: file, line: line)
        let close = elements.filter { $0.id == "pendingTrack.close" && $0.isButton }
            .sorted { $0.frame.minY < $1.frame.minY }
        XCTAssertEqual(close.count, platforms.count, file: file, line: line)
        for (element, platform) in zip(close, platforms) {
            XCTAssertTrue(element.inside("pendingTrack.card." + platform), file: file, line: line)
        }
        let hint = page.texts.text("perm.push.card_hint")
        let action = page.texts.text("perm.push.cta")
        XCTAssertFalse(hint.isEmpty)
        XCTAssertEqual(action, "开启通知")
        let labels = A11yTree.stops(canvas.root).compactMap(\.accessibilityLabel)
        let hints = elements.filter { $0.label == hint }
        let buttons = elements.filter { $0.id == "pendingTrack.notify" && $0.isButton }
        let count = notification == nil ? 0 : 1
        XCTAssertEqual(buttons.count, count, A11yTree.dump(elements), file: file, line: line)
        XCTAssertEqual(hints.count, count, file: file, line: line)
        XCTAssertEqual(labels.filter { $0 == action }.count, count, file: file, line: line)
        XCTAssertEqual(labels.filter { $0 == hint }.count, count, file: file, line: line)
        guard let notification else { return }
        XCTAssertEqual(platforms.first, notification)
        let container = "pendingTrack.card." + notification
        for node in hints + buttons {
            XCTAssertTrue(node.inside(container), "\(node) 未在首张可见卡上", file: file, line: line)
            XCTAssertFalse(node.frame.isEmpty)
            XCTAssertTrue(canvas.window.bounds.intersects(node.frame))
        }
        XCTAssertTrue(buttons.allSatisfy { $0.label == action && !$0.traits.contains(.notEnabled) })
    }

    func activate(_ id: String, on platform: String) throws {
        let matches = elements.filter { $0.id == id && $0.isButton && $0.inside("pendingTrack.card." + platform) }
        let node = try XCTUnwrap(matches.count == 1 ? matches.first : nil, A11yTree.dump(elements))
        guard !node.traits.contains(.notEnabled), canvas.window.bounds.intersects(node.frame) else {
            return XCTFail("目标按钮不可操作 \(node)")
        }
        XCTAssertTrue(A11yTree.activate(node))
    }

    func assertUnused(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(hub.pushRowUsed, file: file, line: line)
        XCTAssertFalse(defaults.bool(forKey: OrderSessionHub.pushRowUsedKey), file: file, line: line)
        XCTAssertEqual(ports.requests, 0, file: file, line: line)
        XCTAssertEqual(ports.prompts, 0, file: file, line: line)
    }

    func expectDecision(_ decision: String) async {
        await waitUntil("本机权限替身未完成") { self.ports.completed == 1 }
        XCTAssertEqual(ports.requests, 1)
        XCTAssertEqual(ports.prompts, 1)
        XCTAssertTrue(hub.pushRowUsed)
        XCTAssertEqual(hub.notification, decision)
        XCTAssertTrue(defaults.bool(forKey: OrderSessionHub.pushRowUsedKey))
    }

    func assertDismissed(_ platforms: [String]) throws {
        let actions = ports.calls.filter { $0.operationId == "dismissPendingTrack" }
        XCTAssertEqual(actions.count, platforms.count)
        for (action, platform) in zip(actions, platforms) {
            XCTAssertEqual(action.pathParams, ["link_id": "lnk-" + platform])
            let body = try XCTUnwrap(action.body)
            let payload = try JSONSerialization.jsonObject(with: Data(body.utf8))
            XCTAssertEqual(payload as? [String: String], ["attempt_id": "att-" + platform + "-01"])
        }
    }
}
