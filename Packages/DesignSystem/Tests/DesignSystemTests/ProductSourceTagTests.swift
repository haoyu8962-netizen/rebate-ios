@testable import DesignSystem
import Generated
import XCTest

/// 03 §10.2 商品标题按店铺类型展示；平台编码仍用于淘宝授权、价格和交易。
@MainActor
final class ProductSourceTagTests: XCTestCase {
    func testShopTypeOnlyChangesTheTaobaoTitle() {
        let examples = [
            ("taobao", "tmall", "tmall", "天猫"), ("taobao", "taobao", "taobao", "淘宝"),
            ("taobao", "", "taobao", "淘宝"), ("taobao", "other", "taobao", "淘宝"),
            ("jd", "tmall", "jd", "京东"), ("pdd", "tmall", "pdd", "拼多多"),
        ]
        for (platform, shop, code, name) in examples {
            var item: [String: Any] = [
                "platform": platform, "title": "示例商品", "cta": ["text_key": "btn.buy"],
                "price_fen": 499, "rebate_basis": "single", "rebate_min_fen": 15, "rebate_max_fen": 15,
            ]
            if !shop.isEmpty {
                item["shop_type"] = shop
            }
            let data = ProductCardMapper.map(item, texts: text).data
            XCTAssertEqual(data.platformCode, platform)
            XCTAssertEqual(data.titleCode, code)
            XCTAssertEqual(data.platformName, name)
            for grid in [false, true] {
                let voice = SearchCardPresentation(data, item: item, grid: grid, texts: text).summary
                XCTAssertTrue(voice.hasPrefix(name + "，示例商品"), voice)
                XCTAssertEqual(voice.components(separatedBy: name).count, 2)
            }
        }
    }

    func testTMallKeepsTaobaoPurchaseStatusRegardlessOfShopMetadata() {
        let card: [String: Any] = [
            "platform": "taobao", "shop_type": "tmall", "title": "示例商品",
            "price_fen": 499, "rebate_basis": "single", "rebate_min_fen": 15, "rebate_max_fen": 15,
            "cta": ["text_key": "btn.buy"],
        ]
        let mapped = ProductCardMapper.map(card, texts: text).data
        XCTAssertEqual(mapped.purchasePlatformName(texts: text), "淘宝")
        let off = ProductCardMapper.applyPurchaseStatus(mapped, statusRaw: "not_launched") { key in
            key == ProductCardKeys.platformComingSoon ? "{platform_name}返利即将开放" : self.text(key)
        }
        XCTAssertEqual(off.titleCode, "tmall")
        XCTAssertEqual(off.platformName, "天猫")
        XCTAssertEqual(off.buyState, .retryLater("淘宝返利即将开放"))
        XCTAssertTrue(off.rebateNotLaunched)
        XCTAssertNil(off.estNet)
    }

    private func text(_ key: String) -> String {
        let names = ["platform.taobao": "淘宝", "platform.jd": "京东", "platform.pdd": "拼多多"]
        return names[key] ?? DefaultTexts.text(key) ?? key
    }
}
