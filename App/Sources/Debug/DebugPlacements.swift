#if DEBUG
import CouliNetwork
import CryptoKit
import Foundation
import HomeCore
import UIKit

/// 只有 DebugFakeHome 完成环境与启动参数检查后才会进入这里。图片由原有假图片协议回答，无外网依赖。
enum DebugPlacements {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var pictures: [String: Data] = [:]
    private static let host = DebugFakeShare.imageHost

    static func image(_ path: String) -> Data? {
        lock.withLock { pictures[path] }
    }

    @MainActor
    static func page(_ key: String) -> Data? {
        guard let slot = PlacementSlot(rawValue: key),
              let mode = UserDefaults.standard.string(forKey: "CouliFakePlacements") else { return nil }
        let end = ISO8601DateFormatter()
        end.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        let expiry = end.string(from: Date().addingTimeInterval(14))
        let block: [String: Any]
        switch (slot, mode) {
        case (.me, "services"), (.me, "expiry"):
            block = grid(expiry: mode == "expiry" ? expiry : nil)
        case (.search, "banner"), (.search, "expiry"):
            block = banner(expiry: mode == "expiry" ? expiry : nil)
        case (.search, "products"):
            block = ["type": "product_scroll", "props": ["title": "今日好价", "more_action": ["route": "Help"]],
                     "data_source": ["kind": "product_pool", "pool_id": "top", "limit": 6], "ad_label": "推广"]
        default: return nil
        }
        let section = block.merging(["version": 1, "id": slot.id]) { first, _ in first }
        return try? JSONSerialization.data(withJSONObject: ["page_key": key, "version": 3, "sections": [section]])
    }

    @MainActor
    private static func grid(expiry: String?) -> [String: Any] {
        let aid = icon("calendar.badge.checkmark", color: .systemOrange)
        let info = icon("questionmark.circle", color: .systemBlue)
        var first: [String: Any] = [
            "title": "签到说明", "icon": aid, "action": ["route": "Help"], "badge": ["kind": "dot"],
        ]
        var mark = ["kind": "text", "text": "新"]
        if let expiry {
            first["end_at"] = expiry
            mark["expire_at"] = expiry
        }
        let list: [[String: Any]] = [
            first, ["title": "帮助中心", "icon": info, "action": ["route": "Help"], "badge": mark],
            [
                "title": "外部地址",
                "icon": info,
                "action": ["route": "ExternalPage", "params": ["url": "https://example.invalid/"]],
            ],
            [
                "title": "未受信任",
                "icon": info,
                "action": ["route": "WebPage", "params": ["url": "https://example.invalid/"]],
            ],
            ["title": "提现", "icon": info, "action": ["route": "Withdraw"]],
            ["title": "搜索优惠", "icon": icon("magnifyingglass", color: .systemTeal), "action": ["route": "Search"]],
            ["title": "消息中心", "icon": icon("bell", color: .systemPurple), "action": ["route": "Messages"]],
        ]
        return ["type": "icon_grid", "props": ["columns": 4], "data_source": ["kind": "static", "items": list]]
    }

    @MainActor
    private static func banner(expiry: String?) -> [String: Any] {
        var section: [String: Any] = [
            "type": "banner", "props": ["height_ratio": 0.36, "autoplay_ms": 0],
            "data_source": ["kind": "static", "items": [
                ["image": artwork(), "alt": "返利使用指南", "ad_label": "推广", "action": ["route": "Help"]],
            ]],
        ]
        section["end_at"] = expiry
        return section
    }

    @MainActor
    private static func icon(_ name: String, color: UIColor) -> [String: String] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120), format: format).pngData { _ in
            let config = UIImage.SymbolConfiguration(pointSize: 84, weight: .semibold)
            guard let image = UIImage(systemName: name, withConfiguration: config)?
                .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
            let scale = 110 / max(image.size.width, image.size.height)
            let width = image.size.width * scale
            let height = image.size.height * scale
            image.draw(in: CGRect(x: (120 - width) / 2, y: (120 - height) / 2, width: width, height: height))
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let path = "/grid/\(hash).png"
        lock.withLock { pictures[path] = data }
        return ["url": "https://\(host)\(path)", "sha256": hash]
    }

    @MainActor
    private static func artwork() -> String {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 360), format: format).pngData { context in
            UIColor(red: 1, green: 0.94, blue: 0.86, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1000, height: 360))
            let ink = UIColor(red: 0.3, green: 0.15, blue: 0.06, alpha: 1)
            for (label, top, size) in [("返利使用指南", 112, 68), ("从领取优惠到确认到账", 220, 38)] {
                (label as NSString).draw(at: CGPoint(x: 60, y: CGFloat(top)), withAttributes: [
                    .font: UIFont.systemFont(ofSize: CGFloat(size), weight: .semibold), .foregroundColor: ink,
                ])
            }
            UIImage(systemName: "ticket.fill")?.withTintColor(.systemOrange, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: 620, y: 92, width: 290, height: 180))
        }
        let path = "/placement/guide.png"
        lock.withLock { pictures[path] = data }
        return "https://\(host)\(path)"
    }
}
#endif
