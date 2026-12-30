import Foundation
import Trade
import TradeJump

/// 走和客户端相同的跳转步骤。只有用于判断成败的系统能力、时钟、上报出口由本机替身提供。
enum JumpSample: String, CaseIterable {
    case taobao, jd, pdd, auth, expired

    var id: String {
        "jump." + rawValue
    }

    var platform: String {
        switch self {
        case .taobao: "taobao"
        case .jd, .expired: "jd"
        case .auth, .pdd: "pdd"
        }
    }

    private var types: [String] {
        switch self {
        case .taobao: [JumpTypes.sdk, JumpTypes.scheme]
        case .jd: [JumpTypes.universalLink, JumpTypes.h5]
        default: [JumpTypes.scheme]
        }
    }

    private var final: String {
        switch self {
        case .taobao, .auth: "opened"
        case .jd: "browser"
        case .pdd, .expired: "failed"
        }
    }

    private var identity: PurchaseIdentity {
        PurchaseIdentity(attemptId: "attempt." + rawValue, linkId: "link." + rawValue)
    }

    private var plan: TradeObject {
        let steps: [TradeObject] = types.map { type in
            var step: TradeObject = ["type": type, "value": "local-sample"]
            if type == JumpTypes.sdk {
                step["sdk"] = ["open_by": "url"]
            }
            return step
        }
        return [
            "primary": steps[0], "fallbacks": Array(steps.dropFirst()),
            "expire_at": self == .expired ? "1970-01-01T00:00:00Z" : "2030-01-01T00:00:00Z",
        ]
    }

    @MainActor func run() async -> LabRecord {
        let ports = LocalJumpPorts(self)
        let service = TradeJumpExecutor(
            ports: ports, baichuan: UnavailableBaichuan(), sink: ports, elapsedMillis: { 0 }, now: { 1000 }
        )
        let outcome = await service.execute(
            plan: plan, platform: platform, installed: ports.installed(platform),
            identity: self == .auth ? nil : identity, allowed: { !Task.isCancelled }
        )
        // 任何超出预期的事件字段都不能进入本机文件。
        guard !outcome.cancelled, outcome.expired == (self == .expired), outcome.run.final == final,
              Self.json(ports.events) == Self.json(expectedEvents), !ports.unexpected else { return failed }
        return record(events: ports.events)
    }

    /// 固定测试时钟下每步耗时为零。独立校对记录的字段、步骤次序、授权不记购买、未执行不记事件。
    private var expectedEvents: [TradeObject] {
        guard self != .auth, self != .expired else { return [] }
        return types.enumerated().map { index, type in
            var fields: TradeObject = [
                "phase": "purchase", "union_platform": platform, "step": type, "installed": "unknown",
                "attempt_id": identity.attemptId, "link_id": identity.linkId, "duration_ms": 0,
                "result": index == 0 ? "failed" : "requested",
            ]
            if index == 0 {
                fields["failure_reason"] = self == .taobao ? "sdk_init_failed" : "step_failed"
            }
            if type == "sdk" {
                fields["sdk_open_by"] = "url"
            }
            return fields
        }
    }

    private static func json(_ events: [TradeObject]) -> String? {
        guard JSONSerialization.isValidJSONObject(events),
              let data = try? JSONSerialization.data(withJSONObject: events, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private var failed: LabRecord {
        LabRecord(id: id, page: .jump, group: platform, passed: false, details: ["final": "unexpected", "events": "[]"])
    }

    private func record(events: [TradeObject]) -> LabRecord {
        guard let encoded = Self.json(events) else { return failed }
        return LabRecord(
            id: id,
            page: .jump,
            group: platform,
            passed: true,
            details: ["final": final, "events": encoded]
        )
    }

    func accepts(_ candidate: LabRecord) -> Bool {
        candidate == record(events: expectedEvents) || candidate == failed
    }
}

@MainActor
private final class LocalJumpPorts: JumpPorts, LinkJumpSink {
    private let sample: JumpSample
    private(set) var events: [TradeObject] = []
    private(set) var unexpected = false

    init(_ sample: JumpSample) {
        self.sample = sample
    }

    func installed(_: String) -> String {
        "unknown"
    }

    func launchApp(type: String, value _: String) async -> Bool {
        if sample == .expired {
            unexpected = true
        }
        return (sample == .taobao || sample == .auth) && type == JumpTypes.scheme
    }

    func openBrowser(_: String) async -> Bool {
        sample == .jd
    }

    func copy(_: String) -> Bool {
        unexpected = true
        return false
    }

    /// 与 AppLinkJumpSink 的契约映射一致，只记录请求是否被接受。
    func report(_ fields: TradeObject) {
        var event = fields
        switch fields["result"] as? String {
        case JumpTypes.launched, JumpTypes.copied: event["result"] = "requested"
        case JumpTypes.failed: event["failure_reason"] = "step_failed"
        case JumpTypes.sdkInitFailed:
            event["result"] = "failed"
            event["failure_reason"] = "sdk_init_failed"
        default: unexpected = true
        }
        events.append(event)
    }
}
