@testable import Clipboard
import XCTest

final class ClipboardLocalFilterTests: XCTestCase {
    func testPureDigitsAndLettersHaveAnInclusiveLimit() {
        for letter in ["7", "A", "z", "Aa"] {
            let text = String(repeating: letter, count: 20 / letter.count)
            XCTAssertEqual(rejection(text), "pure_alnum")
            XCTAssertEqual(rejection(text + String(letter.prefix(1))), "no_link")
        }
        let mixed = String(repeating: "A9", count: 10)
        XCTAssertEqual(rejection(mixed), "no_link")
        XCTAssertEqual(rejection(String(repeating: "8", count: 18) + "\n"), "no_link")
        var rules = ClipboardRules.defaults
        rules.pureAlnumMaxLength = 12
        XCTAssertEqual(rejection("012345678901", rules), "pure_alnum")
        XCTAssertEqual(rejection("0123456789012", rules), "no_link")
        rules.excludedWords = ["A9"]
        XCTAssertEqual(rejection(mixed, rules), "excluded_word")
    }

    func testNoNetworkPayloadForMixedTextWithoutARecognizedLink() {
        let context = ClipboardContext(
            selfWritten: [], prompted: [], inviteEligible: true, selfInviteCode: nil, shareDomains: []
        )
        for text in ["HelloWorld", "01234567890123456789", "aBcD123456", "Aa9876543210987654321"] {
            let result = ClipboardClassifier.classify(
                text: text, context: context, rules: .defaults, nowMs: 1_800_000_000_000
            )
            XCTAssertEqual(result.kindRaw, "none")
            XCTAssertNil(result.uploadText)
            XCTAssertNil(result.inviteCode)
        }
    }

    private func rejection(_ text: String, _ rules: ClipboardRules = .defaults) -> String? {
        ClipboardClassifier.productRejection(text, links: [], rules: rules)
    }
}
