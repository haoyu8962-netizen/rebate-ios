import ProductSearch
@testable import Search
import XCTest

final class SearchPriceFilterTests: XCTestCase {
    private typealias Price = SearchPriceRange

    func testFourPricePresetsUseInclusiveFenAndRoundTripInTheSheet() throws {
        let expected = [
            Price(lower: nil, upper: 2000), Price(lower: 2000, upper: 5000),
            Price(lower: 5000, upper: 10000), Price(lower: 10000, upper: nil),
        ]
        XCTAssertEqual(SearchPricePreset.allCases.map(\.range), expected)
        XCTAssertEqual(Set(SearchPricePreset.allCases.map(\.labelKey)).count, 4)
        for preset in SearchPricePreset.allCases {
            let price = preset.range
            XCTAssertEqual(try Price.parse(price.minimumText, price.maximumText).get(), price)
        }
    }

    func testEditingKeepsTransientDecimalButRejectsAnEntireMalformedPaste() {
        for allowed in ["", "0", "0.", "0.01", ".1", "100000", "100001", "123456789.00"] {
            XCTAssertTrue(Price.allowsEdit(allowed), allowed)
        }
        for denied in ["-42", "1.001", "1.1.1", "0..", "12 ", "2,0", "９", "3e2", "1234567890", "5元"] {
            XCTAssertFalse(Price.allowsEdit(denied), denied)
        }
        XCTAssertEqual(Price.parse("1.", ""), .failure(.outOfRange(lower: true, upper: false)))
    }

    func testSingleSidedEqualAndBoundaryValues() throws {
        XCTAssertEqual(try Price.parse("", "").get(), Price(lower: nil, upper: nil))
        XCTAssertEqual(try Price.parse("0.01", "").get(), Price(lower: 1, upper: nil))
        XCTAssertEqual(try Price.parse(" ", "100000").get(), Price(lower: nil, upper: 10_000_000))
        XCTAssertEqual(try Price.parse("99.9", "99.90").get(), Price(lower: 9990, upper: 9990))
        XCTAssertEqual(try Price.parse("0.29", "100000.00").get(), Price(lower: 29, upper: 10_000_000))
        XCTAssertEqual(Price.parse("99", "98.99"), .failure(.reversed))
    }

    func testInvalidAmountTakesPrecedenceAndIdentifiesTheWrongInput() {
        for amount in ["0", "0.00", "100000.01", "1.233", "-1", "1.", "１", "NaN", "3e1", "1 0", "2,0"] {
            XCTAssertEqual(Price.parse(amount, "1"), .failure(.outOfRange(lower: true, upper: false)), amount)
            XCTAssertEqual(Price.parse("1", amount), .failure(.outOfRange(lower: false, upper: true)), amount)
            XCTAssertEqual(Price.parse(amount, amount), .failure(.outOfRange(lower: true, upper: true)), amount)
        }
    }

    @MainActor
    func testValidRangesMatchSearchControllerForAllBoundaryPairs() {
        let values: [Int64?] = [nil, 0, 1, 2, 2000, 5000, 10000, 9_999_999, 10_000_000, 10_000_001]
        for lower in values {
            for upper in values {
                let price = Price(lower: lower, upper: upper)
                let parsed = try? Price.parse(price.minimumText, price.maximumText).get()
                let valid = SearchController.filtersValid(hasCoupon: true, minFen: lower, maxFen: upper)
                XCTAssertEqual(parsed, valid ? price : nil, "\(price)")
            }
        }
    }

    @MainActor
    func testCloseDiscardsDraftAndOldClosedStatesDoNotResurrectIt() {
        let stale = SearchPageState(priceDraftMin: "10", priceDraftMax: "30", priceSheetOpen: false)
        let page = SearchPageConfig(
            controller: SearchController(api: ManualSearchApi(), config: FakeSearchConfig()),
            history: SearchHistory(), texts: TestTexts(), initialQuery: nil, initialPlatform: nil, restored: stale
        )
        page.start()
        XCTAssertNil(page.priceDraftMin)
        XCTAssertNil(page.priceDraftMax)
        page.showsPriceSheet = true
        page.priceDraftMin = "11"
        page.priceDraftMax = "12"
        page.closePriceSheet()
        let state = page.state()
        XCTAssertFalse(state.priceSheetOpen)
        XCTAssertNil(state.priceDraftMin)
        XCTAssertNil(state.priceDraftMax)
        XCTAssertNil(page.controller.snapshot.priceMinFen)
        XCTAssertNil(page.controller.snapshot.priceMaxFen)
    }
}
