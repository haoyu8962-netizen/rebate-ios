import Foundation
@testable import LocalCheck
import XCTest

@MainActor
final class PasteAcceptanceTests: XCTestCase {
    func testTwentyProductAndFiveInviteSamplesAreDistinctAndClassified() async throws {
        let records = await LabRunner.run(.paste)
        let groups = ["tb_short", "tb_token", "jd", "pdd", "invite"]
        XCTAssertEqual(records.count, 25)
        var originals = Set<String>()
        for group in groups {
            var texts: [String] = []
            for index in 1...5 {
                let id = "paste.\(group).\(index)"
                let record = try XCTUnwrap(records.first { $0.id == id }, id)
                XCTAssertEqual(record.group, group, id)
                XCTAssertEqual(record.page, .paste, id)
                XCTAssertTrue(record.passed, id)
                let text = try XCTUnwrap(record.details["text"], id)
                XCTAssertFalse(text.isEmpty, id)
                XCTAssertTrue(originals.insert(text).inserted, "样例重复 \(id)")
                texts.append(text)
                XCTAssertEqual(record.details["classification"], group == "invite" ? "invite" : "product", id)
                for pattern in ["probableWebURL", "probableWebSearch", "links"] {
                    let observed = try XCTUnwrap(record.details[pattern], "\(id) 缺少 \(pattern)")
                    XCTAssertNotNil(Bool(observed), "\(id) 的 \(pattern) 不是布尔观测值")
                }
            }
            checkShape(texts, group: group)
        }
    }

    private func checkShape(_ texts: [String], group: String) {
        switch group {
        case "tb_token":
            let token = #"([￥¥$€£₤₳¢₴₰])[A-Za-z0-9]{8,16}\1|/CZ[0-9]{4} [A-Za-z0-9]{8,16}/"#
            XCTAssertTrue(texts.allSatisfy { $0.range(of: token, options: .regularExpression) != nil })
            XCTAssertTrue(texts.contains { $0.contains("https://") })
            XCTAssertTrue(texts.contains { !$0.contains("://") })
        case "invite":
            XCTAssertTrue(texts.contains { $0.contains("https://") && $0.contains("/i/") })
            XCTAssertTrue(texts.contains { $0.contains("邀请码") && !$0.contains("://") })
            let code = #"(?<![0-9A-Z])[2-9A-HJ-NP-Z]{6}(?![0-9A-Z])"#
            XCTAssertTrue(texts.allSatisfy { $0.uppercased().range(of: code, options: .regularExpression) != nil })
        default:
            let hosts = ["tb_short": ["tb.cn"], "jd": ["jd.com", "3.cn"], "pdd": ["pinduoduo.com", "yangkeduo.com"]]
            for text in texts {
                let addresses = text.split(whereSeparator: \.isWhitespace)
                    .compactMap { URLComponents(string: String($0)) }
                let matches = addresses.contains { address in
                    guard address.scheme == "https", let host = address.host else { return false }
                    return hosts[group]?.contains { host == $0 || host.hasSuffix("." + $0) } == true
                }
                XCTAssertTrue(matches, "\(group) 样例缺少对应平台的合成链接")
            }
        }
    }

    func testAlreadyCancelledRunReturnsNoPartialBatchOnAnyPage() async {
        for page in LabPage.allCases {
            let task = Task { @MainActor in
                withUnsafeCurrentTask { $0?.cancel() }
                return await LabRunner.run(page)
            }
            let records = await task.value
            XCTAssertTrue(records.isEmpty, page.rawValue)
        }
    }
}
