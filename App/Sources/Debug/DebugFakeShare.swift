#if DEBUG
import ClientCore
import Foundation

/// 本机假服务的分享场景（APP-13s F7；只在 Debug / Staging 编译）。由 `DebugFakeLoginServer`（`-CouliFakeLoginServer`）接管时回答
/// createShare（POST /v1/shares），全部在本机，不连任何地址。假账号用 `-CouliFakeTradeLoggedIn`（已登录、已绑手机），本夹具按已授权淘宝
/// 回答（`auth` 场景除外）。
///
/// - 物料：淘宝样例（copy.parts 全返回、include_default 全选），images = [红底圆圈「1」, 蓝底三角「2」]（测试图主机
///   `share-img.example.invalid`，DebugFakeShareImages 回答），poster_url = null，est_promo ¥2.1。每个新幂等键生成一条新的分享记录，
///   编号 n 递增：link_id `…5a9n`、口令 `₤DBGnShare₤`、短链 `…?e=sharen`——页面上的口令就能看出是不是同一条 link。
/// - 平台幂等（标准模式）：同一个键再来，原样重放存下的回答（0 与 3xxxx），不新建记录；其余结果不存。
/// - 启动参数 `-CouliFakeShare <场景,…>`：
///   `lost` 本进程第一条记录建好后回包丢失（客户端收到断网；同页【重试】同键应拿回同一条 link，退出再进新键新 link）；
///   `fail` 本进程第一次请求回 50303（不存，同键重试即成功）；`auth` 第一次请求回 30101（存下，同键重放；授权后新键成功）；
///   `slow` 每次 3 秒后回答；`imgfail` 第 2 张测试图第一次取回 404（验证单张重试）。
/// - 只读记录：`requests` 按到达顺序记幂等键，`records` 为新建的分享记录数（UI 测试经调试读数核对）。
enum DebugFakeShare {
    static let marker = "COULI_FAKE_SHARE_SERVER_APP13S_IOS_3a9d50"
    static let defaultsKey = "CouliFakeShare"
    static let imageHost = "share-img.example.invalid"
    static let imagePaths = ["/share-test-1-red-circle.png", "/share-test-2-blue-triangle.png"]

    /// 只在分享 UI 测试注入。不读或写系统相册、不跳设置、不写正式节流记录。
    /// 初始未申请，只有真正调用到系统接口的替身后才变为永久拒绝。
    @MainActor
    static func permissionFixture() -> AppPermissions? {
        guard ProcessInfo.processInfo.arguments.contains(DebugFakeLoginServer.launchArgument),
              options.contains("photoPrompt") else { return nil }
        var asked = false
        let file = ClientFile(name: "debug-share-prompt.json", baseDirectory: FileManager.default.temporaryDirectory)
        return AppPermissions(file: file, status: { permission in
            guard permission == "photos" else { return PermissionStatusRaw.unavailable }
            return asked ? PermissionStatusRaw.permanentlyDenied : PermissionStatusRaw.notAsked
        }, systemRequest: { _ in
            asked = true
            return PermissionStatusRaw.unavailable
        }, goToSettings: {})
    }

    enum Reply {
        case answer(code: Int, data: String, delay: TimeInterval)
        case lost(delay: TimeInterval)
    }

    private struct Stored {
        let code: Int
        let data: String
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var stored: [String: Stored] = [:]
    private nonisolated(unsafe) static var seq = 0
    private nonisolated(unsafe) static var used: Set<String> = []
    private nonisolated(unsafe) static var keys: [String] = []

    static var options: Set<String> {
        Set((UserDefaults.standard.string(forKey: defaultsKey) ?? "").split(separator: ",").map(String.init))
    }

    /// 到达顺序的幂等键（只读记录）。
    static var requests: [String] {
        lock.withLock { keys }
    }

    /// 新建的分享记录数（只读记录）。
    static var records: Int {
        lock.withLock { seq }
    }

    /// 只有一次的场景开关：第一次调用返回 true。
    private static func once(_ name: String) -> Bool {
        used.insert(name).inserted
    }

    static func answer(method: String, path: String, headers: [String: String]) -> Reply? {
        guard method == "POST", path == "/v1/shares" else { return nil }
        let options = options
        let delay: TimeInterval = options.contains("slow") ? 3 : 0.6
        let key = headers.first { $0.key.lowercased() == "idempotency-key" }?.value ?? ""
        return lock.withLock {
            keys.append(key)
            if let replay = stored[key] {
                return .answer(code: replay.code, data: replay.data, delay: delay)
            }
            if options.contains("fail"), once("fail") {
                return .answer(code: 50303, data: "{}", delay: delay)
            }
            if options.contains("auth"), once("auth") {
                let data = DebugFakeSearch.json([
                    "auth_url": "https://oauth.example.invalid/authorize?state=debug-share-state",
                    "state": "debug-share-state", "auth_methods": ["web_code"],
                ])
                stored[key] = Stored(code: 30101, data: data)
                return .answer(code: 30101, data: data, delay: delay)
            }
            seq += 1
            let data = materials(seq)
            stored[key] = Stored(code: 0, data: data)
            if options.contains("lost"), once("lost") {
                return .lost(delay: delay)
            }
            return .answer(code: 0, data: data, delay: delay)
        }
    }

    /// 本机假服务总入口用的回答（订单场景的同一种回答：业务码 + data，或断网 = 回包丢失）；不是 createShare 返回 nil。
    static func reply(for request: URLRequest) -> DebugFakeOrders.Reply? {
        let reply = Self.answer(
            method: request.httpMethod ?? "GET", path: request.url?.path ?? "",
            headers: request.allHTTPHeaderFields ?? [:]
        )
        switch reply {
        case let .answer(code, data, delay):
            return .answer(code: code, data: data, headers: [:], delay: delay)
        case .lost:
            return .offline
        case nil:
            return nil
        }
    }

    /// 第 n 条分享记录的物料（淘宝样例；合成值，不是真实平台报文）。
    static func materials(_ number: Int) -> String {
        let tpwd = "₤DBG\(number)Share₤"
        let parts: [String: Any] = [
            "title": "全脂纯牛奶 250ml × 24 盒 整箱装 早餐奶 学生奶",
            "price_line": "券后 ¥46.78 · 12-01 取价",
            "pre_coupon_line": "券前价 ¥56.78",
            "coupon_line": "券面额 ¥10",
            "tpwd_line": "复制 \(tpwd) 打开淘宝",
            "link_line": NSNull(),
        ]
        let order = ["title", "price_line", "pre_coupon_line", "coupon_line", "tpwd_line"]
        let basis = "券后价按单件计算，不含运费及会员价等优惠，以下单页为准"
        let text = (order.compactMap { parts[$0] as? String } + [basis]).joined(separator: "\n")
        return DebugFakeSearch.json([
            "link_id": String(format: "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f%04d", number),
            "share_url": "https://s.click.example.invalid/t?e=share\(number)",
            "tpwd": tpwd,
            "poster_url": NSNull(),
            "images": imagePaths.map { ["url": "https://\(imageHost)\($0)"] },
            "copy": ["default_text": text, "parts": parts, "include_default": order],
            "est_promo": ["rebate_min_fen": 210, "rebate_max_fen": 210, "rebate_basis": "normal"],
            "quoted_at": ISO8601DateFormatter().string(from: Date()),
        ])
    }

    /// 测试图主机上某个地址的字节（`imgfail` 时第 2 张第一次取回 nil）。
    static func image(path: String) -> Data? {
        switch path {
        case imagePaths[0]:
            return DebugFakeShareFixtures.redCircle
        case imagePaths[1]:
            let fail = options.contains("imgfail") && lock.withLock { once("imgfail") }
            return fail ? nil : DebugFakeShareFixtures.blueTriangle
        default:
            return DebugPlacements.image(path)
        }
    }
}

/// 分享测试图主机（APP-13s F7，只在 Debug / Staging 编译）：系统 URLSession.shared 取图时，只接管 `share-img.example.invalid`，按地址回答
/// 两张测试图的原始字节；其余地址 404。不连任何地址。
final class DebugFakeShareImages: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == DebugFakeShare.imageHost
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let data = DebugFakeShare.image(path: url.path)
        let response = HTTPURLResponse(
            url: url, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": data == nil ? "text/plain" : "image/png"]
        )
        client?.urlProtocol(self, didReceive: response ?? URLResponse(), cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
