import Foundation
@testable import LocalCheck
import XCTest

@MainActor
final class JumpAcceptanceTests: XCTestCase {
    private struct Plan {
        let name: String
        let platform: String
        let final: String
        let steps: [String]
        let results: [String]
        let failure: String?
    }

    func testJumpEventsMatchTheLocalSequenceAndFinalWireContract() async throws {
        let plans = [
            Plan(name: "taobao", platform: "taobao", final: "opened", steps: ["sdk", "scheme"],
                 results: ["failed", "requested"], failure: "sdk_init_failed"),
            Plan(name: "jd", platform: "jd", final: "browser", steps: ["universal_link", "h5"],
                 results: ["failed", "requested"], failure: "step_failed"),
            Plan(name: "pdd", platform: "pdd", final: "failed", steps: ["scheme"],
                 results: ["failed"], failure: "step_failed"),
            Plan(name: "auth", platform: "pdd", final: "opened", steps: [], results: [], failure: nil),
            Plan(name: "expired", platform: "jd", final: "failed", steps: [], results: [], failure: nil),
        ]
        let records = await LabRunner.run(.jump)
        XCTAssertEqual(records.count, plans.count)
        var attempts = Set<String>()
        for plan in plans {
            let id = "jump." + plan.name
            let record = try XCTUnwrap(records.first { $0.id == id }, id)
            XCTAssertTrue(record.passed, id)
            XCTAssertEqual(record.page, .jump, id)
            XCTAssertEqual(record.group, plan.platform, id)
            XCTAssertEqual(Set(record.details.keys), ["final", "events"], id)
            XCTAssertEqual(record.details["final"], plan.final, id)
            let json = try XCTUnwrap(record.details["events"], id)
            let decoded = try JSONSerialization.jsonObject(with: Data(json.utf8))
            let events = try XCTUnwrap(decoded as? [[String: Any]], id)
            XCTAssertEqual(events.map { $0["step"] as? String }, plan.steps.map(Optional.some), id)
            XCTAssertEqual(events.map { $0["result"] as? String }, plan.results.map(Optional.some), id)
            guard let first = events.first else { continue }
            let attempt = try XCTUnwrap(first["attempt_id"] as? String, id)
            XCTAssertTrue(attempts.insert(attempt).inserted, "不同方案复用了同一尝试编号")
            for event in events {
                try check(event, plan: plan)
                XCTAssertEqual(event["attempt_id"] as? String, attempt)
                XCTAssertEqual(event["link_id"] as? String, first["link_id"] as? String)
            }
        }
    }

    private func check(_ event: [String: Any], plan: Plan) throws {
        var allowed: Set = [
            "phase", "attempt_id", "link_id", "union_platform", "step", "duration_ms", "installed", "result",
        ]
        if event["step"] as? String == "sdk" {
            allowed.insert("sdk_open_by")
            let openBy = try XCTUnwrap(event["sdk_open_by"] as? String)
            XCTAssertTrue(["url", "code"].contains(openBy))
        }
        if event["result"] as? String == "failed" {
            allowed.insert("failure_reason")
            XCTAssertEqual(event["failure_reason"] as? String, plan.failure)
        }
        XCTAssertEqual(Set(event.keys), allowed, "本地记录只能包含脱敏的事件字段")
        XCTAssertEqual(event["phase"] as? String, "purchase")
        XCTAssertEqual(event["union_platform"] as? String, plan.platform)
        let duration = try XCTUnwrap(event["duration_ms"] as? Int64)
        XCTAssertGreaterThanOrEqual(duration, 0)
        let installed = try XCTUnwrap(event["installed"] as? String)
        XCTAssertTrue(["true", "false", "unknown"].contains(installed))
        for key in ["attempt_id", "link_id"] {
            let value = try XCTUnwrap(event[key] as? String)
            XCTAssertNotNil(value.range(of: #"^[a-zA-Z0-9._-]+$"#, options: .regularExpression))
        }
    }

    func testCallbackDecisionsAndExportableFieldsAreRestricted() async throws {
        let expected = [
            ("tb_valid", "taobao", "accepted"), ("tb_error", "taobao", "incomplete"),
            ("tb_missing", "taobao", "rejected"), ("tb_duplicate", "taobao", "rejected"),
            ("tb_wrong_host", "taobao", "rejected"), ("scheme", "couli", "accepted"),
            ("https", "couli", "accepted"), ("foreign", "couli", "rejected"),
            ("wechat", "wechat", "simulated"),
        ]
        let records = await LabRunner.run(.callback)
        XCTAssertEqual(records.count, expected.count)
        for (name, group, result) in expected {
            let id = "callback." + name
            let record = try XCTUnwrap(records.first { $0.id == id }, id)
            XCTAssertEqual(record.page, .callback)
            XCTAssertEqual(record.group, group, id)
            XCTAssertEqual(record.details, ["result": result], id)
            XCTAssertTrue(record.passed, id)
            let data = try JSONEncoder().encode(record)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(Set(object.keys), ["id", "page", "group", "passed", "details"])
            XCTAssertEqual(object["details"] as? [String: String], ["result": result])
        }
    }

    func testOnlyTheFourExactLocalRoutesResolve() throws {
        let prefix = "couli-local-sample://demo/"
        for page in [LabPage.share, .paste, .jump, .callback] {
            let url = try XCTUnwrap(URL(string: prefix + page.rawValue))
            XCTAssertEqual(LabRunner.destination(url), page)
        }
        let refused = [
            "couli://auth/taobao?code=sample&state=test", "https://demo/share", "couli://r/ProductDetail",
            "couli-local-sample://user@demo/share", "couli-local-sample://demo:443/share",
            "couli-local-sample://demo.invalid/share", "couli-local-sample://DEMO/share",
            "couli-local-sample://%64emo/share", "couli-local-sample:///demo/share",
            prefix, prefix + "unknown", prefix + "share/", prefix + "jump?run=1", prefix + "paste#x",
            prefix + "callback?code=sample", prefix + "callback?", prefix + "callback#",
            prefix + "share/../jump", prefix + "%73hare", prefix + "callback%2F", prefix + "/jump",
        ]
        for raw in refused {
            let url = try XCTUnwrap(URL(string: raw), raw)
            XCTAssertNil(LabRunner.destination(url), raw)
        }
    }
}
