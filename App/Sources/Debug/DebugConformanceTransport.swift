#if DEBUG
import Foundation
import Generated

extension DebugFakeLoginServer {
    /// 只有本机一致性测试的独立参数会加入传输失败桩，其余场景沿用原测试服务。
    static func protocolClasses(for arguments: [String]) -> [AnyClass] {
        #if !STAGING && targetEnvironment(simulator)
        if arguments.contains(launchArgument), arguments.contains("-CouliBridgeConformance"),
           arguments.contains("-CouliConformanceOffline") {
            return [DebugConformanceOffline.self, DebugFakeLoginServer.self]
        }
        #endif
        return [DebugFakeLoginServer.self]
    }
}

#if !STAGING && targetEnvironment(simulator)
/// 本机设备注册照常由假服务完成。三个桥请求从 URLProtocol 这一层模拟断网，
/// 不依赖之前模拟器是否注册过设备，不改 ApiClient 的签名、重试与错误码转换。
private final class DebugConformanceOffline: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool {
        guard let path = request.url?.path, let method = request.httpMethod else { return false }
        return ["getMe", "issueH5Token", "createOrderClaim"].contains {
            guard let operation = ApiOperations.all[$0] else { return false }
            return operation.pathTemplate == path && operation.method == method
        }
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}
#endif
#endif
