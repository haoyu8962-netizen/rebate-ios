import Foundation

/// 03 §4.3。时钟和 saved_at 都是 Unix 毫秒，lkg_max_age_sec 是秒。
struct ConfigFreshness {
    static let defaultSeconds: Int64 = 604_800
    let confirmedAt: Int64
    let maxAgeMillis: Int64

    init(_ file: LKGFile) {
        confirmedAt = file.savedAt
        let raw = file.document.object["lkg_max_age_sec"]
        let seconds = Self.positiveInteger(raw).flatMap { $0 <= Int32.max ? $0 : nil }
        if raw != nil, seconds == nil {
            ConfigLog.invalidKey("lkg_max_age_sec")
        }
        maxAgeMillis = (seconds ?? Self.defaultSeconds) * 1000
    }

    static func positiveInteger(_ raw: Any?) -> Int64? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(number), number.int64Value > 0,
              number.compare(NSNumber(value: number.int64Value)) == .orderedSame else { return nil }
        return number.int64Value
    }

    /// 刚好达到最长时限仍可用。时间缺失、回拨或超过时限都先退回只读。
    func remainingMillis(now: Int64) -> Int64? {
        guard confirmedAt > 0, now >= confirmedAt else { return nil }
        let elapsed = now - confirmedAt
        return elapsed <= maxAgeMillis ? maxAgeMillis - elapsed + 1 : nil
    }
}
