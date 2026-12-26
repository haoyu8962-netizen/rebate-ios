import CryptoKit
import Foundation
import UIKit
import XCTest

struct HomeVisualCase: Codable {
    var name: String
    var page: String
    var scene: String
    var level: String
    var dark: Bool
    var width: Int
    var height: Int
    var category: String

    static func standard(scene: String = "normal", level: String = "guest", width: Int = 390,
                         category: String = "large") -> HomeVisualCase {
        HomeVisualCase(name: scene, page: level == "member" ? "main_v3" : "guest_v3", scene: scene,
                       level: level, dark: false, width: width, height: 844, category: category)
    }
}

enum HomeVisualFiles {
    static var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    static func cases() throws -> [HomeVisualCase] {
        struct Manifest: Decodable { let fixtureSHA256: String; let cases: [HomeVisualCase] }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: root.appendingPathComponent(
            "specs/home-visual-cases.json"
        )))
        let data = try Data(contentsOf: root
            .appendingPathComponent("contracts/snapshot/specs/client/home-sdui-vectors.json"))
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), manifest.fixtureSHA256)
        // FU-X-CLIP-DEFAULT-ON（test-change）：剪贴板用途说明弹层停用（变更记录 §2 第 1、5 行），HomeClipboardConsent-v3 两例删除，44 → 42
        XCTAssertEqual(manifest.cases.count, 42)
        XCTAssertEqual(Set(manifest.cases.map(\.name)).count, 42)
        XCTAssertFalse(manifest.cases.contains { $0.scene == "consent" })
        return manifest.cases
    }

    static func request(_ item: HomeVisualCase, overrides: HomeVisualRequestOverrides = .init()) throws -> String {
        let data = try Data(contentsOf: root
            .appendingPathComponent("contracts/snapshot/specs/client/home-sdui-vectors.json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let pages = try XCTUnwrap(root["goldenPages"] as? [String: Any])
        var page = try XCTUnwrap(pages[item.page] as? [String: Any])
        if item.scene == "rank" {
            var sections = try XCTUnwrap(page["sections"] as? [[String: Any]])
            var source = try XCTUnwrap(sections[0]["data_source"] as? [String: Any])
            var icons = try XCTUnwrap(source["items"] as? [[String: Any]])
            icons[8] = ["title": "热销榜", "icon": "https://img.example.test/rank.png", "action": ["route": "HotRankList"]]
            source["items"] = icons
            sections[0]["data_source"] = source
            page["sections"] = sections
        }
        if item.scene.hasPrefix("stress_") || item.scene.hasPrefix("no_rebate_") {
            let kind = String(item.scene.split(separator: "_").last ?? "")
            var sections = try XCTUnwrap(page["sectionItems"] as? [String: Any])
            var response = try XCTUnwrap(sections[kind] as? [String: Any])
            var cards = try XCTUnwrap(response["items"] as? [[String: Any]])
            for index in cards.indices {
                if item.scene.hasPrefix("stress_") {
                    cards[index]["price_fen"] = 10999999
                    cards[index]["coupon_fen"] = 1000000
                    cards[index]["final_price_fen"] = 9999999
                    cards[index]["rebate_min_fen"] = 8888888
                    cards[index]["rebate_max_fen"] = 9999999
                    cards[index]["est_net_price_fen"] = 1111111
                } else {
                    // #24 test-change BR-PRICE-08：普通无返利卡退出首页。淘礼金例外仅给淘宝，保留其他平台的原始正常卡。
                    if item.scene.hasPrefix("no_rebate_tlj_") {
                        guard cards[index]["platform"] as? String == "taobao" else { continue }
                        cards[index]["tlj"] = ["amount_fen": 100, "remain": 5, "kind": "ours"] as [String: Any]
                    }
                    cards[index]["coupon_fen"] = 0
                    cards[index]["final_price_fen"] = cards[index]["price_fen"]
                    cards[index]["rebate_basis"] = "no_rebate"
                    cards[index]["rebate_min_fen"] = NSNull()
                    cards[index]["rebate_max_fen"] = NSNull()
                    cards[index]["est_net_price_fen"] = NSNull()
                    cards[index]["disclaimer_keys"] = ["price_basis.general"]
                    cards[index]["benefit_tags"] = [] as [String]
                }
            }
            response["items"] = cards; sections[kind] = response; page["sectionItems"] = sections
        }
        page = try overrides.page(page)
        let settings = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
        let envelope: [String: Any] = ["version": 1, "settings": settings, "fixture": page,
                                       "popup": try overrides.popup(pages["popup"]), "banner": pages["banner"] ?? [:],
                                       "notice": try overrides.notice(pages["notice_static"])]
        return try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]).base64EncodedString()
    }
}

/// 生产 App 的 Debug 启动适配器接口见 handback §2。未接入时明确失败，不跳过、不回退旧 main。
@MainActor
class HomeVisualUITestCase: XCTestCase {
    var app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        await MainActor.run { app.terminate() }
    }

    func launch(_ item: HomeVisualCase = .standard(), overrides: HomeVisualRequestOverrides = .init()) throws {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-CouliPrivacyPreset", item.level == "basic" ? "basic" : "consented",
                               "-CouliFakeLoginServer", "-CouliHomeTestReset", "1", "-CouliHideDebugInfo", "1",
                               "-CouliUpdateReset", "1", "-CouliHomeVisual", "1"]
        app.launchEnvironment["COULI_HOME_VISUAL_REQUEST"] = try HomeVisualFiles.request(item, overrides: overrides)
        app.launchEnvironment["COULI_HOME_VISUAL_CLIP"] = overrides.popupClip?.base64EncodedString()
        app.launch()
        XCTAssertTrue(element("home.visual.ready").waitForExistence(timeout: 20), "缺 Debug 场景接线，不能用旧 main 冒充")
        XCTAssertEqual(element("home.visual.ready").value as? String, item.name)
        XCTAssertTrue(ShellTabBar.bar(app).exists)
        let state = try diagnostics()
        XCTAssertEqual(state.level, item.level)
        XCTAssertEqual(state.scene, item.scene)
        if !["loading", "invalid", "bundled"].contains(item.scene) {
            XCTAssertEqual(state.pageVersion, 31)
        }
        XCTAssertEqual(state.unexpectedRequests, 0, "所有图片和 API 必须使用本机替身")
        if ["normal", "rank"].contains(item.scene) {
            XCTAssertEqual(state.sectionCounts, ["icons": 10, "scroll": 3, "activities": item.level == "member" ? 2 : 1,
                                                 "grid": 2, "feed": overrides.longFeed ?? 4])
        }
    }

    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// 先往下找；到底还没有，再往回找一遍：慢机器上目标可能在第一眼还没就位时就被划过去，只往下划再也碰不到它。
    /// `forTap` 为 false 时用原判据（不看标签栏），给不点按、要目标停在原位置的用例（如锚点行偏移）。
    func reveal(_ id: String, forTap: Bool = true) throws -> XCUIElement {
        let target = element(id)
        for scrollsBack in [false, true] {
            for _ in 0..<24 {
                if isRevealed(target, forTap: forTap) {
                    return target
                }
                let list = element("home.list")
                if scrollsBack {
                    list.swipeDown(velocity: .slow)
                } else {
                    list.swipeUp(velocity: .slow)
                }
            }
        }
        XCTFail("上下各找一遍仍不可达：\(id)")
        return target
    }

    /// 第 4 批新稿：isHittable 在目标压着标签栏时也为真（实测 i 中心落在标签栏上，点按被标签栏接走）；
    /// 有标签栏时要点按点（tap() 点元素中心）在标签栏容器上沿之上才算到位，没有标签栏时维持原判据（frame 放在 exists 之后取）。
    private func isRevealed(_ target: XCUIElement, forTap: Bool) -> Bool {
        guard target.exists, target.isHittable else { return false }
        return !forTap || (ShellTabBar.visibleBottom(app).map { target.frame.midY < $0 } ?? true)
    }

    struct Diagnostics: Decodable {
        let level: String
        let scene: String
        let pageVersion: Int
        let source: String?
        let sectionCounts: [String: Int]
        let pageRequests: Int
        let sectionRequests: Int
        let parseRequests: Int
        let clipboardReads: Int
        let promptIdentity: String?
        let unexpectedRequests: Int
        let pasteControlClass: String
        let nativeRevision: Int
        let settled: Bool
    }

    func diagnostics() throws -> Diagnostics {
        try decode("home.visual.diagnostics", as: Diagnostics.self)
    }

    func decode<Value: Decodable>(_ id: String, as type: Value.Type) throws -> Value {
        let json = try XCTUnwrap(element(id).value as? String, "缺少诊断值：\(id)")
        return try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    /// 命中区下限 44pt；减 0.01 只为吸收滚动后帧坐标的浮点误差（如 43.99999999999994），不是放宽 44pt 要求。
    private static let minimumHitSide: CGFloat = 44 - 0.01

    func assertHit(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(target.exists, file: file, line: line)
        XCTAssertTrue(target.isHittable, file: file, line: line)
        XCTAssertGreaterThanOrEqual(target.frame.width, Self.minimumHitSide, file: file, line: line)
        XCTAssertGreaterThanOrEqual(target.frame.height, Self.minimumHitSide, file: file, line: line)
    }

    func keepTree(_ name: String) {
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + "-accessibility-tree"
        tree.lifetime = .keepAlways
        add(tree)
    }
}
