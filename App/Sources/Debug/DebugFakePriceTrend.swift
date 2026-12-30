#if DEBUG
import Foundation

extension DebugFakeSearch {
    /// 只供本机的商品详情交互测试。记录跨月，最后一笔与当前报价有意不同。
    static func priceTrend(path: String, platform: String?) -> Answer {
        guard let platform, let decoded = path.removingPercentEncoding else {
            return Answer(code: 20001, data: "{}")
        }
        let source = platform == "pdd" ? "price_trend.source.pdd" : "price_trend.source"
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-CouliTrendError") {
            return Answer(code: 50401, data: "{}")
        }
        guard decoded.hasSuffix(":milk/price-trend") else {
            return Answer(code: 0, data: json([
                "status": "no_data", "window_days": 30, "source_key": source + ".general",
                "start_date": NSNull(), "points": [],
            ]))
        }
        let samples = [
            ("2026-11-28", 5290), ("2026-11-30", 5190), ("2026-12-02", 5190), ("2026-12-06", 4990),
            ("2026-12-08", 4890), ("2026-12-09", 4490), ("2026-12-12", 4990), ("2026-12-14", 4990),
            ("2026-12-16", 4890), ("2026-12-19", 4990), ("2026-12-22", 4790), ("2026-12-25", 4790),
        ]
        var data: [String: Any] = [
            "status": "ok", "window_days": 30, "source_key": source, "start_date": samples[0].0,
            "points": samples.map { ["date": $0.0, "final_price_fen": $0.1] as [String: Any] },
        ]
        if !arguments.contains("-CouliTrendOldServer") {
            data["mode_price_fen"] = 4990
        }
        return Answer(code: 0, data: json(data))
    }
}
#endif
