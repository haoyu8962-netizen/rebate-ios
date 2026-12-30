import Foundation

/// BR-TEXT-29。首页、我的、搜索共用北京时间的左闭右开区间，禁止将解析失败的日期当成无限期。
struct HomeSchedule: Sendable {
    let start: Int64?
    let end: Int64?

    init() {
        start = nil
        end = nil
    }

    init?(_ item: [String: Any]) {
        start = HomeEntryValue.instant(item["start_at"])
        end = HomeEntryValue.instant(item["end_at"])
        if item["start_at"] != nil, start == nil {
            return nil
        }
        if item["end_at"] != nil, end == nil {
            return nil
        }
        if let start, let end, start >= end {
            return nil
        }
    }

    func contains(_ now: Int64) -> Bool {
        (start.map { $0 <= now } ?? true) && (end.map { now < $0 } ?? true)
    }
}

extension HomeSection {
    func active(at now: Int64) -> Bool {
        schedule.contains(now) && (popup?.schedule.contains(now) ?? true)
    }

    /// 首屏从缓存恢复时也不能提前展示。服务端不会提前下发，客户端只排失效计时。
    func nextExpiry(at now: Int64) -> Int64? {
        guard active(at: now) else { return nil }
        return [schedule.end, popup?.schedule.end].compactMap(\.self).min()
    }

    func canOpen(slot: Int, now: Int64) -> Bool {
        guard active(at: now) else { return false }
        guard slot > 0, source == "static", type != "notice_bar", type != "popup" else { return true }
        return items.indices.contains(slot - 1) && items[slot - 1].schedule.contains(now)
    }
}
