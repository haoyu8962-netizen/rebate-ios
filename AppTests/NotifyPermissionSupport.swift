@testable import Couli
import CouliNetwork
import Foundation
import MeCore
import SwiftUI

/// 可由用例切换的前后台状态：经生产页面自己读的 `scenePhase` 环境值送进去，不直接调执行器的刷新。
@MainActor
final class NotifyPhaseBox: ObservableObject {
    @Published var phase = ScenePhase.active
}

struct NotifyPhaseScreen: View {
    @ObservedObject var box: NotifyPhaseBox
    let screen: AnyView

    var body: some View {
        screen.environment(\.scenePhase, box.phase)
    }
}

/// 服务类推送后端：开关初值、读取是否失败由用例给；记下每次写入的值。
final class RecordingNotifyBackend: NotifyBackend, @unchecked Sendable {
    private let lock = NSLock()
    private let service: Bool
    private let readable: Bool
    private var written: [Bool] = []

    init(service: Bool, readable: Bool = true) {
        self.service = service
        self.readable = readable
    }

    var puts: [Bool] {
        lock.withLock { written }
    }

    func get(owner _: RequestOwnership?, allowed _: @escaping @Sendable () -> Bool) async -> ApiResult {
        guard readable else {
            return .failure(code: 50001, msg: "", data: nil, traceId: "notify-permission-0001",
                            effect: ErrorEffect(code: 50001, kind: .toast), idempotencyKey: nil)
        }
        return .success(data: Data("{\"service\":\(service)}".utf8), traceId: nil, idempotencyKey: nil)
    }

    func put(service: Bool, owner _: RequestOwnership?,
             allowed _: @escaping @Sendable () -> Bool) async -> ApiResult {
        lock.withLock { written.append(service) }
        return .success(data: Data("{}".utf8), traceId: nil, idempotencyKey: nil)
    }
}

/// 真实 `AppMe` 环境，只把权限查询挂住，由用例按次序放行（「还没查到」与「旧查询晚到」）。
@MainActor
final class HeldPermissionEnv: MeEnv {
    private let base: AppMe
    private var waiting: [CheckedContinuation<String, Never>?] = []

    init(base: AppMe) {
        self.base = base
    }

    /// 至今发起过的查询次数。
    var queries: Int {
        waiting.count
    }

    func release(_ index: Int, _ status: String) {
        guard waiting.indices.contains(index) else { return }
        waiting[index]?.resume(returning: status)
        waiting[index] = nil
    }

    func releaseAll() {
        waiting.indices.forEach { release($0, "unavailable") }
    }

    func permissionStatus(_: String) async -> String {
        await withCheckedContinuation { waiting.append($0) }
    }

    func identity() -> MeIdentity {
        base.identity()
    }

    func isCurrent(_ identity: MeIdentity) -> Bool {
        base.isCurrent(identity)
    }

    func check(_ identity: MeIdentity) -> IdentityCheck {
        base.check(identity)
    }

    func recheckIdentity() {
        base.recheckIdentity()
    }

    func sessionScope() -> String {
        base.sessionScope()
    }

    func open(_ route: String, params: [String: String], from page: UUID?) {
        base.open(route, params: params, from: page)
    }

    func copy(_ text: String) -> Bool {
        base.copy(text)
    }

    func configObject(_ key: String) -> Any? {
        base.configObject(key)
    }

    func availableRoutes() -> Set<String> {
        base.availableRoutes()
    }

    func earningsFlag() -> Bool? {
        base.earningsFlag()
    }

    func customerService(from route: String) {
        base.customerService(from: route)
    }

    func permissionDeniedAt(_ type: String) -> Int64? {
        base.permissionDeniedAt(type)
    }

    func openNotificationSettings() {
        base.openNotificationSettings()
    }

    func openAppSettings() {
        base.openAppSettings()
    }

    func permissionEntries() -> [[String: Any]] {
        base.permissionEntries()
    }

    func requestFullFunction() {
        base.requestFullFunction()
    }

    func forceUpdateContext() -> Bool {
        base.forceUpdateContext()
    }

    func enteredBy10006(_ identity: MeIdentity) -> Bool {
        base.enteredBy10006(identity)
    }

    func deviceRegistered() -> Bool {
        base.deviceRegistered()
    }

    func consentedPrivacyVersion() -> Int? {
        base.consentedPrivacyVersion()
    }

    func legalPrivacyVersion() -> Int? {
        base.legalPrivacyVersion()
    }

    func cacheBytes() async -> Int64? {
        await base.cacheBytes()
    }

    func clearCache() async -> Bool {
        await base.clearCache()
    }

    var appVersion: String {
        base.appVersion
    }

    var appBuild: String {
        base.appBuild
    }

    func diagnosticsFields() -> [String: Any] {
        base.diagnosticsFields()
    }

    func logout(_ identity: MeIdentity, from page: UUID?) {
        base.logout(identity, from: page)
    }

    func withdrawConsent(_ identity: MeIdentity) {
        base.withdrawConsent(identity)
    }

    func close(page: UUID) -> Bool {
        base.close(page: page)
    }

    func tipsReset() {
        base.tipsReset()
    }

    func nowMillis() -> Int64 {
        base.nowMillis()
    }

    func displayNowMillis() -> Int64 {
        base.displayNowMillis()
    }
}
