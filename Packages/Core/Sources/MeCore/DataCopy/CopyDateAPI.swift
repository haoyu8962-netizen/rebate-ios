import CouliNetwork

/// 副本下载仅使用当前签名响应的服务端时间。其他「我的」请求不收集响应头。
protocol CopyDateAPI: MeApi {
    func sendWithResponseDate(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, sendAllowed: @escaping @Sendable () -> Bool,
        expected: RequestOwnership?
    ) async -> (ApiResult, Int64?)
}

extension ApiClient: CopyDateAPI {}

/// 每次点按单独持有响应时间，仍由 MeRequests 管理取消、禁用期和请求归属。
@MainActor
final class CopyDownloadRequest: MeApi {
    private let api: MeApi
    private(set) var responseDate: Int64?

    init(api: MeApi) {
        self.api = api
    }

    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, sendAllowed: @escaping @Sendable () -> Bool,
        expected: RequestOwnership?
    ) async -> ApiResult {
        guard let dated = api as? CopyDateAPI else {
            return await api.send(call, isValid: isValid, sendAllowed: sendAllowed, expected: expected)
        }
        let (result, date) = await dated.sendWithResponseDate(
            call, isValid: isValid, sendAllowed: sendAllowed, expected: expected
        )
        responseDate = date
        return result
    }
}
