@testable import BridgeHost
import Foundation
import XCTest

final class InviteRewardBridgeTests: XCTestCase {
    private func fields(_ invite: String, keys: [String] = ["invite"]) -> [String: Any]? {
        let config = #"{"invite":\#(invite),"other":true}"#
        let answer = WebConfigReader.h5Values(configJson: config, keys: keys)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(answer))
        XCTAssertNil(answer["other"])
        return answer["invite"] as? [String: Any]
    }

    func testInviteDisplayOnlyWhenExplicitlyRequested() throws {
        let campaign = #"{"reward_enabled":true,"reward_amount_fen":2147483647,"eligibility_days":30,"extra":"ignore"}"#
        XCTAssertNil(fields(campaign, keys: []))
        XCTAssertNil(fields(campaign, keys: ["invite.reward_enabled", "other"]))
        let result = try XCTUnwrap(fields(campaign, keys: ["invite", "invite", "other"]))
        XCTAssertEqual(result["reward_amount_fen"] as? Int64, 2_147_483_647)
        XCTAssertEqual(result["eligibility_days"] as? Int32, 30)
        XCTAssertEqual(result.count, 3)
        XCTAssertNil(result["extra"])
    }

    func testNoCampaignIfFlagOrAmountIsMalformed() {
        let invalid = ["null", "true", "{}", "[]", #"{"reward_enabled":true}"#,
                       #"{"reward_enabled":1,"reward_amount_fen":100}"#,
                       #"{"reward_enabled":"true","reward_amount_fen":100}"#]
        for value in invalid {
            XCTAssertNil(fields(value), value)
        }
        for value in [
            "false",
            "true",
            "null",
            "0",
            "-1",
            "0.6",
            "100.0",
            #""250""#,
            "2147483648",
            "9223372036854775808",
        ] {
            XCTAssertNil(fields(#"{"reward_enabled":true,"reward_amount_fen":\#(value)}"#), value)
        }
    }

    func testInvalidDaysNeverBecomePromiseAndDisabledCampaignHasNoAmount() throws {
        for value in ["true", "false", "null", "-10", "0", "1.2", #""2""#, "2147483648"] {
            let config = #"{"reward_enabled":true,"reward_amount_fen":1,"eligibility_days":\#(value)}"#
            let reward = try XCTUnwrap(fields(config))
            XCTAssertNil(reward["eligibility_days"], value)
            XCTAssertEqual(reward["reward_amount_fen"] as? Int64, 1)
        }
        let disabled = try XCTUnwrap(fields(#"{"reward_enabled":false,"reward_amount_fen":1,"eligibility_days":10}"#))
        XCTAssertEqual(disabled as? [String: Bool], ["reward_enabled": false])
    }
}
