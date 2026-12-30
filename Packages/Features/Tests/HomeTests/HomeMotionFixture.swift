import CryptoKit
import Foundation
@testable import Home
import HomeCore
import XCTest

/// 原创无声礼盒，盖子在中间一秒抬起再落下。首尾姿态相同，以便核对图层首帧。
struct HomeMotionFixture: Sendable {
    static let image = "https://img.example.com/popup.png"
    let source: HomePopupAnimation
    let data: Data

    init(_ bytes: Data) throws {
        data = bytes
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        source = try XCTUnwrap(HomePopupAnimation(
            ["url": "https://img.example.com/media/\(digest).json", "sha256": digest],
            fallback: Self.image
        ))
    }

    init(changes: [String: Any] = [:]) throws {
        let file = URL(fileURLWithPath: #filePath)
        let directory = (0..<5).reduce(file) { path, _ in path.deletingLastPathComponent() }
        let bytes = try Data(contentsOf: directory.appendingPathComponent("specs/home-popup-gift.json"))
        if changes.isEmpty {
            try self.init(bytes)
            return
        }
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        root.merge(changes) { _, replacement in replacement }
        try self.init(JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]))
    }

    /// 黄金图的窗口稳定等待可能超过一秒。把原素材的位移轨道取 t=0 处的值，
    /// 避免 CI 忙时截到礼盒已经抬起的中间帧。完整轨道在系统截图及播放器测试里覆盖。
    func freezePositionAtStart() throws -> HomeMotionFixture {
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var layers = try XCTUnwrap(payload["layers"] as? [[String: Any]])
        for index in layers.indices {
            var transform = try XCTUnwrap(layers[index]["ks"] as? [String: Any])
            let position = try XCTUnwrap(transform["p"] as? [String: Any])
            guard position["a"] as? Int == 1 else { continue }
            let frames = try XCTUnwrap(position["k"] as? [[String: Any]])
            let first = try XCTUnwrap(frames.first)
            XCTAssertEqual(first["t"] as? Int, 0)
            let start = try XCTUnwrap(first["s"] as? [Int])
            transform["p"] = ["a": 0, "k": start] as [String: Any]
            layers[index]["ks"] = transform
        }
        return try HomeMotionFixture(changes: ["layers": layers])
    }

    func response(policy: URLCache.StoragePolicy = .allowed) -> CachedURLResponse {
        let response = URLResponse(url: source.url, mimeType: "application/json",
                                   expectedContentLength: data.count, textEncodingName: nil)
        return CachedURLResponse(response: response, data: data, userInfo: nil, storagePolicy: policy)
    }

    @MainActor
    func popup(images: HomeImageLoader? = nil) async throws -> HomePopupUi {
        var page = try XCTUnwrap(SnapshotKit.goldenPages()["popup"] as? [String: Any])
        var section = try XCTUnwrap((page["sections"] as? [[String: Any]])?.first)
        var props = try XCTUnwrap(section["props"] as? [String: Any])
        props["lottie"] = ["url": source.url.absoluteString, "sha256": source.digest]
        props["alt"] = "礼盒"
        section["props"] = props
        section["ad_label"] = "推广"
        page["sections"] = [section]
        let name = "home-motion-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let controller = HomeController(
            identity: HomeIdentity(env: "test", level: .guest, userId: nil, loginEpoch: nil),
            deps: SnapshotKit.deps(page: page, defaults: defaults, images: images)
        )
        defer { controller.invalidate() }
        controller.start()
        await controller.whenIdle()
        let popup = try XCTUnwrap(controller.state.popup)
        XCTAssertEqual(popup.image, Self.image)
        XCTAssertEqual(popup.animation, source)
        XCTAssertEqual(popup.alt, "礼盒")
        XCTAssertTrue(popup.clickable)
        return popup
    }
}
