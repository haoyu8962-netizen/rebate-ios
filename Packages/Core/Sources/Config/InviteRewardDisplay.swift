import Foundation

/// BR-INV-24 ⑨。登录和邀请页共用生效配置的一次快照，字段类型及金额上限取自 ConfigInvite。
public enum InviteRewardDisplay: Sendable, Equatable {
    case disabled
    case active(amountFen: Int64, eligibilityDays: Int32?)

    public init?(_ value: Any?) {
        guard let row = value as? [String: Any], let enabled = row["reward_enabled"] as? NSNumber,
              CFGetTypeID(enabled) == CFBooleanGetTypeID() else { return nil }
        guard enabled.boolValue else {
            self = .disabled
            return
        }
        guard let amount = Self.positiveInteger(row["reward_amount_fen"]) else { return nil }
        let days = Self.positiveInteger(row["eligibility_days"]).flatMap(Int32.init(exactly:))
        self = .active(amountFen: amount, eligibilityDays: days)
    }

    private static func positiveInteger(_ raw: Any?) -> Int64? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(number), let value = Int64(number.stringValue),
              value > 0, value <= Int64(Int32.max) else { return nil }
        return value
    }
}
