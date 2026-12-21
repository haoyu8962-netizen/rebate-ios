@testable import DesignSystem
import Generated
import SwiftUI
import XCTest

@MainActor
final class AgentProductTests: XCTestCase {
    func testMatchingAndSubtitleFollowServerTagWithoutRepeatingMoney() {
        let card = Samples.card(title: "A", priceFen: 5500, couponFen: 1000, basis: .normal,
                                minFen: 234, maxFen: 234, estNetFen: 4266, buyBase: "购买")
        let appearance = AgentProductPresentation(
            data: card, shopType: "tmall", match: "spec_unconfirmed", spec: "24 盒"
        )
        XCTAssertEqual(appearance.platform, "天猫")
        XCTAssertEqual(appearance.code, "tmall")
        XCTAssertEqual(appearance.condition, "规格待确认")
        XCTAssertTrue(appearance.lines.contains("标题显示为24 盒"))
        XCTAssertFalse(appearance.speech.contains("券前"))
        XCTAssertFalse(appearance.speech.contains("预估返"))
        XCTAssertFalse(appearance.speech.contains("2.34"))
        XCTAssertTrue(appearance.speech.contains("规格待确认"))
        XCTAssertTrue(ProductCardSpeech.list(card).contains("券前"))
        XCTAssertEqual(appearance.buttonTitle.components(separatedBy: "2.34").count, 2)
    }

    func testLoginUnknownRangeAndHiddenAmounts() {
        func appearance(_ basis: RebateBasis, high: Int64 = 234, hide: Bool = false,
                        loading: Bool = false) -> AgentProductPresentation {
            var card = Samples.card(title: "A", priceFen: 5500, basis: basis, minFen: 234,
                                    maxFen: high, buyBase: "购买预估返 ¥2.34")
            card.amountHidden = hide
            if loading {
                card.buyState = .loading
            }
            return AgentProductPresentation(data: card, shopType: nil, match: "matched", spec: nil)
        }
        let unknown = appearance(.amountUnknown)
        XCTAssertEqual(unknown.lines.filter { $0.contains("金额以订单为准") }.count, 1)
        XCTAssertEqual(appearance(.loginRequired).buttonTitle, "登录查看返利")
        for card in [appearance(.normal, high: 444), appearance(.normal, hide: true),
                     appearance(.normal, loading: true), unknown] {
            XCTAssertFalse(card.speech.contains("2.34"))
            XCTAssertFalse(card.buttonTitle.contains("2.34"))
            XCTAssertFalse(card.buttonTitle.contains("4.44"))
        }
    }

    func testNarrowLargeTextCanRenderARealProductView() throws {
        let data = Samples.card(title: String(repeating: "蓝牙耳机", count: 12), priceFen: 5500,
                                couponFen: 1000, basis: .normal, minFen: 234, maxFen: 234, buyBase: "购买")
        let presentation = AgentProductPresentation(data: data, shopType: nil, match: "relaxed", spec: nil)
        let view = ProductCard(data, agent: presentation, onBuy: {}, image: { Color.clear })
            .frame(width: 320).background(CouliColor.backgroundSurface)
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, .accessibility2)
        let image = try XCTUnwrap(ImageRenderer(content: view).uiImage)
        XCTAssertEqual(image.size.width, 320)
        XCTAssertGreaterThan(image.size.height, 100)
        let attachment = XCTAttachment(image: image)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
