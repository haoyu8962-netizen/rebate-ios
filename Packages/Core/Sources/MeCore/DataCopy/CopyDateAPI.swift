import CouliNetwork

/// 副本下载仅使用当前签名响应的服务端时间。其他「我的」请求不收集响应头。
protocol CopyDateAPI: MeApi {
    func sendWithResponseDate(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, sendAllowed: @escaping @Sendable () -> Bool,
        expected: RequestOwnership?
    ) async -> (ApiResult, Int64?)
}
