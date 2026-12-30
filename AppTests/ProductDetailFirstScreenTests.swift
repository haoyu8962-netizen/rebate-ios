@testable import Couli
import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// UI-r4 商品详情的首屏和二级页。报价、优惠明细及返利说明分别对应 shopping.js、board.js 与 assets/kit.js。
/// 预估返后哪里都不显示（BR-PRICE-09）；正常报价不显示取价时间（BR-PRICE-11）；入账句不在详情出现（BR-PRICE-03 细则）。
@MainActor
final class ProductDetailFirstScreenTests: ProductVisualTestCase {
    private static let ax3 = UIContentSizeCategory.accessibilityExtraLarge
    private static let couponAmountIDs = ["product.amount.before", "product.amount.coupon", "product.amount.final"]

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    // MARK: - 首屏

    func testOfferAndEntriesFitAboveBottomBarWithoutScrolling() async throws {
        for dark in [false, true] {
            let page = try await open("tb_coupon_range", canvas: .init(height: 844, dark: dark)).0
            let bar = try page.probes.rect("product.bottomBar")
            let visible = CGRect(x: 0, y: 54, width: 390, height: bar.minY - 54)
            for id in ["product.title", "product.amount.price", "product.rebateTag", "product.amount.rebate.min",
                       "product.amount.rebate.max"] {
                assertInside(try page.probes.rect(id), visible, "不滚动就能看到 \(id)（dark=\(dark)）")
            }
            XCTAssertEqual(page.probes["product.amount.price"]?.text, "¥46.78")
            XCTAssertEqual(page.probes["product.amount.rebate.min"]?.text, "¥1.23")
            XCTAssertEqual(page.probes["product.amount.rebate.max"]?.text, "–¥2.34")

            let coupon = try entry(ProductDetailEntry.coupon, on: page)
            let info = try entry(ProductDetailEntry.rebateInfo, on: page)
            XCTAssertTrue(Self.compact(coupon.label).contains("10券"), "入口写券额：\(coupon.label)")
            try assertQuoteLayout(page, coupon: coupon, mayWrap: false)
            let hits = try [("券入口", coupon.frame), ("说明入口", info.frame),
                            ("问问 AI", page.probes.rect("product.askAI")), ("购买", page.probes.rect("product.buy"))]
            for (index, lhs) in hits.enumerated() {
                for rhs in hits.dropFirst(index + 1) {
                    assertDisjoint(lhs.1, rhs.1, "\(lhs.0)与\(rhs.0)命中区不重叠")
                }
            }
            assertInside(coupon.frame, visible, "券入口在首屏")
            assertInside(info.frame, visible, "说明入口在首屏")
        }
    }

    func testFirstScreenOmitsSecondaryContentOnEveryPlatform() async throws {
        for (id, statuses) in [("tb_coupon_range", [:]), ("jd_no_coupon_single", [:]), ("pdd_coupon", ["pdd": "on"]),
                               ("presale", [:]), ("login_required", [:])] as [(String, [String: String])] {
            let card = try ProductVisualCards.screenshotCard(id)
            let page = try await open(card: card, statuses: statuses).0
            try assertFirstScreenOmitsSecondary(page, card: card, name: id)
            let title = try XCTUnwrap(card["title"] as? String)
            let elements = try A11yTree.elements(XCTUnwrap(page.window))
            XCTAssertTrue(elements.contains { $0.id == "product.title" && $0.label.hasSuffix(title) },
                          "\(id)：标题须完整朗读商品名。\(A11yTree.dump(elements))")
            let price = try XCTUnwrap(card["final_price_fen"] as? Int)
            XCTAssertEqual(page.probes["product.amount.price"]?.text, CouliFormat.money(fen: Int64(price)), id)
            XCTAssertNotNil(page.probes["product.rebateTag"], "\(id)：返利位仍在首屏")
            if id == "presale" {
                let labels = try A11yTree.elements(XCTUnwrap(page.window)).map(\.label)
                XCTAssertTrue(labels.contains { $0.contains("定金与尾款以下单页为准") }, "预售说明不属于口径小字，照常显示")
            }
        }
    }

    /// 降级提示保留；边界沿用 BR-PRICE-11（正好 300 秒不提示）。
    func testStaleQuoteKeepsNoticeOnFirstScreenAndFreshQuoteDoesNot() async throws {
        let stale = try ProductVisualCards.screenshotCard("stale")
        var late = try ProductVisualCards.screenshotCard("tb_coupon_range")
        late["age_sec"] = 301
        for (name, card) in [("stale", stale), ("age 301", late)] {
            let page = try await open(card: card).0
            let notice = try page.probes.rect("product.fetchedAt")
            assertInside(notice, try page.probes.rect("product.card"), "\(name)：提示在价格卡内")
            XCTAssertLessThan(notice.maxY, try page.probes.rect("product.bottomBar").minY, "\(name)：提示在首屏")
            let coupon = try entry(ProductDetailEntry.coupon, on: page)
            XCTAssertLessThan(coupon.frame.midY, notice.midY, "\(name)：提示在券入口下方")
            let labels = try A11yTree.elements(XCTUnwrap(page.window)).map(\.label)
            XCTAssertTrue(labels.contains {
                $0.contains("取价") && $0.contains("10:00") && $0.contains("价格可能已变化，以下单页为准")
            }, "\(name)：\(labels)")
            try assertFirstScreenOmitsSecondary(page, card: card, stale: true, name: name)
        }
        var fresh = try ProductVisualCards.screenshotCard("tb_coupon_range")
        fresh["age_sec"] = 300
        try await assertFirstScreenOmitsSecondary(open(card: fresh).0, card: fresh, name: "age 300")
    }

    // MARK: - 优惠明细

    func testCouponSheetShowsExactAmountsInOrderAndCloses() async throws {
        for (id, dark, amounts) in [
            ("tb_coupon_range", false, ["56.78", "10", "46.78"]),
            ("tb_coupon_range", true, ["56.78", "10", "46.78"]),
            ("pdd_coupon", false, ["15.34", "3", "12.34"]),
        ] {
            let page = try await open(id, statuses: id == "pdd_coupon" ? ["pdd": "on"] : [:],
                                      canvas: .init(dark: dark)).0
            let sheet = try await openCoupon(page)
            try assertCoupon(sheet, page: page, card: ProductVisualCards.card(id), amounts: amounts)
            try await closeSecondary(sheet, on: page)
            XCTAssertEqual(AppStubProtocol.requests.filter { $0.path.hasPrefix("/v1/products/") }.count, 1,
                           "看说明只用已返回的字段，不再请求")
            XCTAssertFalse(AppStubProtocol.requests.contains { $0.path.hasSuffix("/open") }, "看说明不触发购买")
        }
    }

    /// 购买复核改价后，二级页也要换成新价，不能留旧数。
    func testCouponSheetFollowsRecheckedPrice() async throws {
        for scenario in [ProductRecheck.price, .priceRebate] {
            let page = try await openAfterCancellation(scenario, canvas: .init()).0
            let sheet = try await openCoupon(page)
            try assertCoupon(sheet, page: page, card: ProductVisualCards.card(scenario.expectedCard),
                             amounts: ["59.9", "10", "49.9"])
            try await closeSecondary(sheet, on: page)
        }
    }

    /// 200% 窄屏：原来锁在首屏副行上的「金额完整、放大、不越界、不重叠」随内容移到二级页。
    func testCouponSheetAmountsStayWholeAtLargeTextOnNarrowScreen() async throws {
        let page = try await open("tb_coupon_range", canvas: .init(width: 320, size: .accessibility3)).0
        let coupon = try entry(ProductDetailEntry.coupon, on: page)
        try assertQuoteLayout(page, coupon: coupon, mayWrap: true)
        let sheet = try await openCoupon(page, large: Self.ax3)
        XCTAssertGreaterThan(sheet.scale, 0)
        try assertCoupon(sheet, page: page, card: ProductVisualCards.card("tb_coupon_range"),
                         amounts: ["56.78", "10", "46.78"])
        let parts = try Self.couponAmountIDs.map {
            try XCTUnwrap(page.probes[$0], "二级页要上报 \($0)")
        }
        for part in parts {
            XCTAssertGreaterThan(part.naturalWidth, 0, "\(part.id)：须上报自然宽度")
            XCTAssertGreaterThanOrEqual(part.rect.width / sheet.scale, part.naturalWidth - 0.5, "\(part.id) 被截断")
            XCTAssertGreaterThan(part.fontSize, part.baseFontSize, "\(part.id) 字号随系统放大")
            XCTAssertGreaterThanOrEqual(part.rect.minX, sheet.frame.minX - 0.5, "\(part.id) 不越出左侧")
            XCTAssertLessThanOrEqual(part.rect.maxX, sheet.frame.maxX + 0.5, "\(part.id) 不越出右侧")
        }
        assertDisjoint(parts[0].rect, parts[2].rect, "券前与券后金额不重叠")
    }

    /// 无券、金额未知、价格不可用：没有券入口，也不露任何可推出的券前价。
    func testCouponEntryIsAbsentWithoutAKnownCoupon() async throws {
        for (id, statuses) in [("jd_no_coupon_single", [:]), ("amount_unknown", ["pdd": "on"]),
                               ("pdd_amount_unknown_priced", ["pdd": "on"]),
                               ("price_unavailable", [:])] as [(String, [String: String])] {
            let page = try await open(id, statuses: statuses).0
            XCTAssertTrue(try hasNode("product.buy", on: page), "\(id)：前提，读屏树已建好")
            XCTAssertFalse(try hasNode(ProductDetailEntry.coupon, on: page), "\(id)：不显示券入口")
            if id != "jd_no_coupon_single" {
                XCTAssertTrue(page.probes.ids(prefix: "product.amount").isEmpty, "\(id)：不显示任何金额")
                let labels = try A11yTree.elements(XCTUnwrap(page.window)).map(\.label)
                for amount in ["15.34", "12.34", "45.55", "1.23", "2.34", "¥", "￥"] {
                    XCTAssertFalse(labels.contains { $0.contains(amount) }, "\(id)：不能读出 \(amount)")
                }
            }
        }
    }

    // MARK: - 返利说明与【问问 AI】

    /// UI-r4 board.js 的 info 固定使用 kit.js 的两条原文。有券按券后价，无券按一般价格。
    func testRebateInfoHasTwoSentencesAndNoAmounts() async throws {
        for (id, statuses) in [("tb_coupon_range", [:]), ("jd_no_coupon_single", [:]),
                               ("pdd_coupon", ["pdd": "on"])] as [(String, [String: String])] {
            let card = try ProductVisualCards.card(id)
            let hasCoupon = try XCTUnwrap(card["coupon_fen"] as? Int) > 0
            let basis = hasCoupon ? "券后价按单件计算，不含运费及会员价等优惠，以下单页为准"
                : "价格按单件计算，不含运费及会员价等优惠，以下单页为准"
            let rebate = "预估返利以平台结算为准，未结算或订单失效时不返"
            let page = try await open(id, statuses: statuses).0
            let info = try await openSecondary(ProductDetailEntry.rebateInfo, on: page)
            XCTAssertEqual(info.labels.filter { !$0.isEmpty }, ["价格与返利说明", basis, rebate, "知道了"],
                           "\(id)：价格句在前、返利句在后，即使卡片只下发价格口径也要两句\n\(info.text)")
            XCTAssertEqual(info.numbers, [], "\(id)：说明里不写金额\n\(info.text)")
            XCTAssertEqual(info.text.contains("券后"), hasCoupon, "\(id)：无券不说「券后」\n\(info.text)")
            try await closeSecondary(info, on: page)
        }
    }

    func testAskAIStillWorksAfterReadingCouponSheet() async throws {
        let page = try await open("tb_coupon_range").0
        let sheet = try await openCoupon(page)
        try await closeSecondary(sheet, on: page)
        XCTAssertTrue(A11yTree.activate(try entry("product.askAI", on: page)))
        XCTAssertEqual(page.fixture.routing.router.lastDecision?.route, "AgentChat")
        XCTAssertEqual(page.fixture.routing.router.tabRoot.route, "AgentChat")
    }

    // MARK: - 判据

    /// UI-r4 的 shopQuote4 是居中、可换行的价格组。普通画布放得下时必须同行，窄屏不足时整块向下移。
    private func assertQuoteLayout(_ page: ProductVisualHost, coupon: A11yNode, mayWrap: Bool) throws {
        let price = try page.probes.rect("product.amount.price")
        let card = try page.probes.rect("product.card")
        let tag = try XCTUnwrap(page.probes["product.coupon.tag"])
        let hit = coupon.frame
        XCTAssertEqual(tag.text, "¥10 券")
        XCTAssertTrue(coupon.label.contains("优惠明细"), "券入口须读出操作名称")
        assertInside(price, card, "主价在报价卡内")
        assertInside(hit, card, "券入口命中区在报价卡内")
        assertInside(tag.rect, hit, "券额完整落在可点区域内")
        assertDisjoint(price, hit, "主价与券入口不能重叠")
        if sameRow(price, hit) {
            XCTAssertLessThanOrEqual(price.maxX, hit.minX + 0.5, "同行时主价在左，券在右")
            assertNear(price.midY, hit.midY, 1, "同行时垂直居中")
        } else {
            XCTAssertTrue(mayWrap, "标准字号 390pt 画布有足够空间，券应与主价同行")
            XCTAssertGreaterThanOrEqual(hit.minY, price.maxY - 0.5, "空间不足时券只能换到主价下方")
            let right = card.maxX - CouliSpacing.s4
            XCTAssertGreaterThan(price.maxX + CouliSpacing.s3 + hit.width, right - 0.5, "放得下时不得强制折行")
        }
        let info = try entry(ProductDetailEntry.rebateInfo, on: page)
        XCTAssertTrue(info.label.contains("价格与返利说明"))
        assertDisjoint(hit, info.frame, "券入口与返利说明命中区不能重叠")
        XCTAssertLessThanOrEqual(max(price.maxY, hit.maxY), info.frame.minY + 0.5, "价格组在返利说明上方")
        XCTAssertLessThanOrEqual(info.frame.maxY, try page.probes.rect("product.title").minY + 0.5,
                                 "返利说明在商品标题上方")
    }

    private func openCoupon(_ page: ProductVisualHost, large: UIContentSizeCategory? = nil,
                            file: StaticString = #filePath, line: UInt = #line) async throws -> ProductSecondaryPage {
        try await openSecondary(ProductDetailEntry.coupon, marker: ProductDetailEntry.couponSheet, on: page,
                                large: large, file: file, line: line)
    }

    /// UI-r4 shopping.js 的 coupon 和 shopCouponTerms4。可见金额继续使用 BR-TEXT-10 的 ASCII 负号。
    private func assertCoupon(_ sheet: ProductSecondaryPage, page: ProductVisualHost, card: [String: Any],
                              amounts: [String], file: StaticString = #filePath, line: UInt = #line) throws {
        let title = try XCTUnwrap(card["title"] as? String, file: file, line: line)
        XCTAssertFalse(title.isEmpty, file: file, line: line)
        let isPdd = card["platform"] as? String == "pdd"
        let platform = isPdd ? "拼多多" : "淘宝"
        let terms = isPdd ? "选择拼单购买，结算时核对券是否抵扣。" : "在淘宝领券后，结算时核对抵扣金额。"
        let prefix = isPdd ? "拼单" : ""
        let expected = [
            "优惠明细", "\(prefix)券前价，\(amounts[0]) 元", "优惠券，负 \(amounts[1]) 元",
            "\(prefix)券后价，\(amounts[2]) 元", "\(platform)，\(title)", terms, "知道了",
        ]
        XCTAssertEqual(sheet.labels.filter { !$0.isEmpty }, expected,
                       "三行金额之后应为平台、完整商品名及本平台提示\n\(sheet.text)", file: file, line: line)
        let text = sheet.textWithoutTitleAndExpiry(title)
        XCTAssertEqual(ProductSecondaryPage.numbers(in: text), amounts,
                       "除商品名与有效期外只有三个金额，依次为券前、券额、券后\n\(sheet.text)", file: file, line: line)
        if !isPdd {
            XCTAssertFalse(text.contains("拼单"), "只有拼多多说「拼单」\n\(sheet.text)", file: file, line: line)
        }
        let parts = try Self.couponAmountIDs.map { try XCTUnwrap(page.probes[$0], file: file, line: line) }
        XCTAssertEqual(parts.map(\.text), ["¥" + amounts[0], "-¥" + amounts[1], "¥" + amounts[2]],
                       "金额完整，券额的 ASCII 负号在 ¥ 前", file: file, line: line)
        for (earlier, later) in zip(parts, parts.dropFirst()) {
            XCTAssertLessThanOrEqual(earlier.rect.maxY, later.rect.minY + 0.5,
                                     "券前、减额和券后应分三行依次排列", file: file, line: line)
            assertDisjoint(earlier.rect, later.rect, "金额不能重叠", file: file, line: line)
        }
        XCTAssertFalse(sheet.text.contains("单件计算"), "优惠明细不混入价格口径", file: file, line: line)
        XCTAssertFalse(sheet.text.contains("原价"), "不用「原价」", file: file, line: line)
    }

    private static func compact(_ label: String) -> String {
        label.filter { !" ¥元".contains($0) }
    }
}
