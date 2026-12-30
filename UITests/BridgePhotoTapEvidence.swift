import Foundation
import XCTest

/// 03 §5.3、§5.5 ⑦–⑨。期望值独立于被测 App 的报告和映射函数。
enum BridgePhotoCase: String {
    case granted, partial, failed, denied, cancelled, closing

    var code: Int {
        switch self {
        case .granted, .partial: 0
        case .failed, .closing: 90500
        case .denied, .cancelled: 90004
        }
    }

    var fetched: [Int] {
        switch self {
        case .granted, .partial, .failed: [0, 1, 2]
        case .denied, .cancelled, .closing: []
        }
    }

    var written: [Int] {
        switch self {
        case .granted: [0, 1, 2]
        case .partial: [0, 2]
        case .failed, .denied, .cancelled, .closing: []
        }
    }

    /// contracts/texts.default.json 的三个锁定文案。终态页只有对应的一条。
    var prompt: (key: String, text: String)? {
        switch self {
        case .granted: ("share.saved", "已保存 3 张图片到相册")
        case .partial: ("share.save_images.partial", "已保存 2/3 张图片，其余保存失败")
        case .failed, .denied: ("share.save_images.failed", "图片保存失败，请稍后重试")
        case .cancelled, .closing: nil
        }
    }

    var report: [String: Any]? {
        guard self != .closing else { return nil }
        let items: [[String: Any]] = (0..<3).map { index in
            if written.contains(index) {
                return ["index": index, "status": "saved"]
            }
            if self == .cancelled {
                return ["index": index, "status": "cancelled"]
            }
            let reason = self == .denied ? "permission_denied" : "download_failed"
            return ["index": index, "status": "failed", "reason": reason]
        }
        let cancelled = self == .cancelled ? 3 : 0
        return [
            "total": 3, "succeeded": written.count, "failed": 3 - written.count - cancelled,
            "cancelled": cancelled, "items": items,
        ]
    }
}

/// 数组逐笔留证。按 id 建表前先检查次数，避免用后一条覆盖前一条重复响应。
struct BridgePhotoEvidence {
    typealias Object = [String: Any]
    static let save = "photo-save"
    static let close = "photo-close"
    let scenario: String
    let host: String
    let requests: [String]
    let native: [Object]
    let web: [Object]
    let ask: Int
    let fetch: [Int]
    let write: [Int]
    let saved: [Int]
    let late: Int
    let prompts: [String]

    init?(_ label: String) {
        guard let raw = try? JSONSerialization.jsonObject(with: Data(label.utf8)) as? Object,
              let scenario = raw["scenario"] as? String, let host = raw["host"] as? String,
              let requests = raw["requests"] as? [String], let native = raw["native"] as? [Object],
              let web = raw["web"] as? [Object], let ask = raw["ask"] as? Int,
              let fetch = raw["fetch"] as? [Int], let write = raw["write"] as? [Int],
              let saved = raw["saved"] as? [Int], let late = raw["late"] as? Int,
              let prompts = raw["prompts"] as? [String] else { return nil }
        self.scenario = scenario
        self.host = host
        self.requests = requests
        self.native = native
        self.web = web
        self.ask = ask
        self.fetch = fetch
        self.write = write
        self.saved = saved
        self.late = late
        self.prompts = prompts
    }

    func checkIdleOrWaiting(_ kind: BridgePhotoCase, host: String, waiting: Bool) {
        XCTAssertEqual(scenario, kind.rawValue)
        XCTAssertEqual(self.host, host)
        XCTAssertEqual(requests, waiting ? [Self.save] : [])
        XCTAssertEqual(ask, waiting ? 1 : 0)
        XCTAssertTrue(native.isEmpty)
        XCTAssertTrue(web.isEmpty)
        XCTAssertTrue(fetch.isEmpty)
        XCTAssertTrue(write.isEmpty)
        XCTAssertTrue(saved.isEmpty)
        XCTAssertTrue(prompts.isEmpty)
        XCTAssertEqual(late, 0)
    }

    func checkTerminal(_ kind: BridgePhotoCase, host: String, resumed: Bool = false) throws {
        XCTAssertEqual(scenario, kind.rawValue)
        XCTAssertEqual(self.host, host)
        let closing = kind == .closing
        XCTAssertEqual(requests, closing ? [Self.save, Self.close] : [Self.save])
        XCTAssertEqual(ask, 1)
        XCTAssertEqual(fetch, kind.fetched)
        XCTAssertEqual(write, kind.written)
        XCTAssertEqual(saved, kind.written)
        XCTAssertEqual(late, resumed ? 1 : 0)
        XCTAssertEqual(prompts, kind.prompt.map { [$0.key] } ?? [])
        XCTAssertEqual(native.count, closing ? 2 : 1)
        try checkReply(Self.save, code: kind.code, data: kind.report)
        if closing {
            try checkReply(Self.close, code: 0, data: [:])
        }
        let received = try web.map { try XCTUnwrap($0["id"] as? String) }
        XCTAssertEqual(Set(received).count, web.count, "同一条调用的网页实收不得重复")
        if !closing {
            XCTAssertEqual(received, [Self.save])
        }
        // 页面关闭后不补读已销毁的文档。任何已观察到的网页回包必须与原生实际交付逐字段一致。
        for entry in web {
            let id = try XCTUnwrap(entry["id"] as? String)
            let sent = try XCTUnwrap(native.first { $0["id"] as? String == id })
            XCTAssertEqual(try Self.bytes(sent), try Self.bytes(entry), id)
        }
    }

    private func checkReply(_ id: String, code: Int, data: Object?) throws {
        let matches = native.filter { $0["id"] as? String == id }
        XCTAssertEqual(matches.count, 1, id)
        let response = try XCTUnwrap(matches.first)
        let message = try XCTUnwrap(response["msg"] as? String)
        XCTAssertEqual(message.isEmpty, code == 0)
        var expected: Object = ["id": id, "code": code, "msg": message]
        expected["data"] = data
        // 精确比较序号、次序、原因、各类张数与字段集合。不会把 true 当作整数 1。
        XCTAssertEqual(try Self.bytes(response), try Self.bytes(expected), "\(id) \(response)")
    }

    private static func bytes(_ value: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }
}
