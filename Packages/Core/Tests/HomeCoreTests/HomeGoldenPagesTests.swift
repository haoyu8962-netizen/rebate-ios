import Foundation
@testable import HomeCore
import XCTest

/// APP-11-ios-sdui。真实编排样例既有后台保存校验的反例，也有客户端应局部容错的反例。
/// 期望独立维护，重新同步输入不能顺带改变判定。任何新增文件都必须有归类。
final class HomeGoldenPagesTests: XCTestCase {
    typealias Object = [String: Any]

    func testEveryPinnedPage() throws {
        let root = try HomeVectors.root("home-golden-vectors.json")
        let pages = try XCTUnwrap(root["pages"] as? Object)
        XCTAssertEqual(pages.count, 48)
        for name in pages.keys.sorted() {
            let raw = try XCTUnwrap(pages[name] as? Object, name)
            let data = try JSONSerialization.data(withJSONObject: raw)
            switch raw["page_key"] as? String {
            case "me": try checkServices(name, data: data)
            case "search": try checkSearch(name, data: data)
            default:
                let page = try XCTUnwrap(HomeJson.parse(data, platform: "ios", appVersion: "1.0.0"), name)
                if name.hasPrefix("invalid/") {
                    checkInvalid(String(name.dropFirst("invalid/".count)), page: page)
                } else {
                    checkHome(name, page: page)
                }
            }
        }
    }

    func testOnlyValidatedDescriptorsSurviveAndBadAnimationKeepsFallback() throws {
        let root = try HomeVectors.root("home-golden-vectors.json")
        let pages = try XCTUnwrap(root["pages"] as? Object)
        for (name, raw) in pages where name.contains("popup-lottie") && !name.hasSuffix("no-image") {
            let data = try JSONSerialization.data(withJSONObject: raw)
            let page = try XCTUnwrap(HomeJson.parse(data, platform: "ios", appVersion: "1.0.0"))
            let popup = try XCTUnwrap(page.sections.first?.popup, name)
            XCTAssertEqual(popup.animation != nil, name == "popup-lottie", name)
            XCTAssertTrue(popup.image.hasPrefix("https://"), name)
        }
    }

    func testPopupAlternativeTextIsOptionalAndValidated() throws {
        let root = try HomeVectors.root("home-golden-vectors.json")
        let pages = try XCTUnwrap(root["pages"] as? Object)
        for name in ["popup-lottie", "popup-static", "invalid/popup-alt-41", "invalid/popup-alt-empty"] {
            let raw = try XCTUnwrap(pages[name])
            let data = try JSONSerialization.data(withJSONObject: raw)
            let page = try XCTUnwrap(HomeJson.parse(data, platform: "ios", appVersion: "1.0.0"))
            let popup = try XCTUnwrap(page.sections.first?.popup)
            XCTAssertEqual(popup.alt, name == "popup-lottie" ? "邀请好友赚奖励" : nil, name)
        }
        XCTAssertNil(HomePublishedSection.accessibleName("   "))
        XCTAssertNil(HomePublishedSection.accessibleName("不换\n行"))
        XCTAssertEqual(HomePublishedSection.accessibleName(String(repeating: "好", count: 40))?.count, 40)
    }

    private func checkHome(_ name: String, page: HomePage) {
        let kept: [String: [String]] = [
            "conditions": (1...6).map { "cond_\($0)" },
            "external-page": ["ext_banner"],
            "home-full": ["banner_main", "icons", "hot_scroll", "p1", "activity", "notice", "feed", "popup"],
            "min-app-version": ["no_gate"],
            "notice-bar-api": ["notice_cms"], "notice-bar-static": ["notice"],
            "popup-lottie": ["popup"], "popup-scheduled": ["popup"], "popup-static": ["popup"],
            "union-material": ["material_scroll", "material_grid", "feed"], "unknown-type": ["p1"],
        ]
        var skipped: [String] = []
        if name == "unknown-type" {
            skipped = ["future_card"]
        }
        if name == "min-app-version" {
            skipped = ["all_platforms", "no_harmony", "android_only"]
        }
        XCTAssertEqual(page.sections.map(\.id), kept[name], name)
        XCTAssertEqual(page.skipped.map(\.id), skipped, name)
        XCTAssertEqual(page.dropped.map(\.id), [], name)
        if name == "home-full" {
            XCTAssertEqual(page.sections.map(\.items.count), [2, 4, 0, 0, 2, 0, 0, 0])
            XCTAssertEqual(page.sections.first?.adLabel, "推广")
            XCTAssertEqual(page.sections.first { $0.id == "icons" }?.columns, 4)
        }
        if name == "union-material" {
            XCTAssertEqual(page.sections.first { $0.id == "material_grid" }?.columns, 1)
        }
    }

    private func checkInvalid(_ name: String, page: HomePage) {
        let rejected: [String: String] = [
            "ad-label-not-banner": "p1", "condition-null": "p1", "condition-true": "p1",
            "condition-unknown-key": "p1", "api-with-path": "notice_cms",
            "notice-bar-api-with-items": "notice_cms", "notice-bar-api-wrong-type": "p1",
            "notice-bar-static-items-in-source": "notice", "popup-lottie-no-image": "popup",
            "product-grid-columns-3": "p1", "union-material-empty-channels": "feed",
            "union-material-platforms": "feed",
        ]
        if let id = rejected[name] {
            XCTAssertEqual(page.sections.map(\.id), [], name)
            XCTAssertEqual(page.dropped.map(\.id), [id], name)
            XCTAssertTrue(page.skipped.isEmpty, name)
            return
        }
        XCTAssertTrue(page.dropped.isEmpty, name)
        switch name {
        case "min-app-version-bad":
            XCTAssertEqual(page.skipped.map(\.id), ["p1"])
            XCTAssertTrue(page.sections.isEmpty)
        case "banner-item-badge":
            XCTAssertEqual(page.sections.map(\.id), ["banner_main"])
            XCTAssertEqual(page.sections.first?.items.count, 2)
            XCTAssertTrue(page.sections.flatMap(\.items).allSatisfy { $0.badge == nil })
        case "popup-alt-41", "popup-alt-empty", "popup-lottie-extra-key", "popup-lottie-http",
             "popup-lottie-no-sha256", "popup-lottie-sha256-63", "popup-lottie-sha256-uppercase", "two-popups":
            // 无效的可选动效不能影响静态图。只有第一个可用弹窗参加冷启动仲裁。
            XCTAssertEqual(page.sections.map(\.id), ["popup"], name)
            XCTAssertNotNil(page.sections.first?.popup, name)
        default: XCTFail("需要补充首屏反例的期望 \(name)")
        }
    }

    private func checkServices(_ name: String, data: Data) throws {
        let now = try XCTUnwrap(HomeEntryValue.instant("2026-11-11T12:00:00+08:00"))
        // 此处只测契约的结构准入。路由上线版本、H5 域名由 App 的实际路由表再次过滤。
        let page = PlacementPage.decode(data, slot: .me, version: "1.0.0", now: now)?
            .allowing { !["ExternalPage", "LaborAgreement", "InviteShare"].contains($0.route) }
        switch name {
        case "invalid/me-items-over-limit", "invalid/me-unlisted-type":
            XCTAssertNil(page, name)
        case "me-more-services", "invalid/me-invite-share", "invalid/me-labor-agreement":
            XCTAssertEqual(page?.items.map(\.id), [0, 1, 2, 3], name)
            XCTAssertEqual(page?.problems.isEmpty, name == "me-more-services", name)
        case "invalid/me-badge-overlong", "invalid/me-icon-and-image", "invalid/me-icon-digest-unbound":
            XCTAssertEqual(page?.items.map(\.id), [1, 2, 3], name)
        case "invalid/me-item-end-at-utc":
            XCTAssertEqual(page?.items.map(\.id), [0, 1, 3], name)
        case "invalid/me-external-page":
            XCTAssertEqual(page?.items.map(\.id), [0, 2, 3], name)
        default: XCTFail("需要补充服务入口的期望 \(name)")
        }
    }

    private func checkSearch(_ name: String, data: Data) throws {
        let now = try XCTUnwrap(HomeEntryValue.instant("2026-11-22T12:00:00+08:00"))
        let page = PlacementPage.decode(data, slot: .search, version: "1.0.0", now: now)?
            .allowing { $0.route != "ExternalPage" }
        switch name {
        case "invalid/search-two-top-slots", "invalid/search-unlisted-type": XCTAssertNil(page, name)
        case "search-top-products":
            XCTAssertEqual(page?.kind, .products)
            XCTAssertEqual(page?.more?.route, "HotRankList")
        case "invalid/search-more-external":
            XCTAssertEqual(page?.kind, .products)
            XCTAssertNil(page?.more)
            XCTAssertEqual(page?.problems, ["invalid_target"])
        case "search-top-banner":
            XCTAssertEqual(page?.items.map(\.id), [0, 1])
        default: XCTFail("需要补充搜索入口的期望 \(name)")
        }
    }
}
