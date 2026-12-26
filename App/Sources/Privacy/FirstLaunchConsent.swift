import CouliNetwork
import Foundation
import MeCore

/// 设备注册、冷启动重试与用户撤回可能交错，写出前也要复核同意周期。
final class ConsentReportPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true

    func check() -> Bool {
        lock.withLock { valid }
    }

    func invalidate() {
        lock.withLock { valid = false }
    }
}

struct FirstLaunchConsent: Equatable {
    let version: Int
    let at: Int64

    var call: ApiCall {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let time = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(at) / 1000))
        return ApiCall(operationId: "recordConsent", body: MeJson.text([
            "type": "privacy", "accepted": true, "channel": "first_launch", "version": version, "client_at": time,
        ]))
    }
}

extension AppNetwork {
    /// BR-ID-11、12：同意时离线也保留点击时间，注册成功后按该记录补报，不阻塞初始化。
    /// recordConsent 只插入、不支持幂等。发出前消费，确定本地拒绝才交给下次正常注册重试。
    func reportFirstConsent(_ consent: FirstLaunchConsent) async {
        guard let privacy = source.privacy, privacy.pendingFirstConsent == consent,
              source.credentialsReadableNow else { return }
        let owner = ownershipNow()
        let permit = privacy.firstLaunchPermit
        privacy.consumeFirstConsent()
        let result = await client.send(
            consent.call, isValid: { permit.check() }, sendAllowed: { permit.check() }, expected: owner
        )
        guard case .localReject = result, permit.check(), ownershipNow() == owner else { return }
        privacy.restoreIfUnsent(consent)
    }
}
