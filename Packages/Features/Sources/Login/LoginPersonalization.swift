import Foundation
import Session

/// BR-ID-13 / CT-02ze。登录执行器只负责带上设备自己的选择与时间，合并结果由账号服务决定。
/// 只给已提交的新会话回写结果，旧服务没有返回这个字段时保留原选择。
@MainActor
public struct LoginPersonalization {
    let off: Bool
    let switchedAt: Int64?
    let received: @MainActor (Bool, UInt64) -> Void

    public init(off: Bool, switchedAt: Int64?, received: @escaping @MainActor (Bool, UInt64) -> Void) {
        self.off = off
        self.switchedAt = switchedAt
        self.received = received
    }

    func add(to body: inout [String: Any]) {
        // 未切换过、之前一次失败回滚时的 0、超出 RFC 3339 范围的本地值都不代表用户选择。
        guard let switchedAt, (1...253_402_300_799_999).contains(switchedAt) else { return }
        body["personalization"] = ["off": off, "switched_at": LoginService.isoTime(switchedAt)]
    }

    func accept(_ data: [String: Any], saved: UInt64?) {
        guard let saved, let tokens = data["tokens"] as? [String: Any],
              tokens["session_scope"] as? String == SessionScope.full,
              let flag = data["personalization_off"] as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID()
        else { return }
        received(flag.boolValue, saved)
    }
}

/// 同一份请求和版本快照一起保留到会话提交，避免把在途期间的再次切换当成旧值。
@MainActor
struct LoginSubmission {
    let body: String
    private let personalization: LoginPersonalization?

    func response(_ data: Data?, saved: UInt64?) -> [String: Any] {
        let object = LoginService.object(data)
        personalization?.accept(object, saved: saved)
        return object
    }

    init(_ values: [String: Any], personalization: LoginPersonalization?) {
        self.personalization = personalization
        var object = values
        personalization?.add(to: &object)
        body = LoginService.json(object)
    }
}
