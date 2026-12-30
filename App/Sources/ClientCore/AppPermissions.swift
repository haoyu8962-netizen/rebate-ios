import ClientCore
import Foundation
import Generated
import UIKit

/// App 的权限申请入口（03 §4.9；APP-03b）：持有 Core 的 `PermissionRequester`，用途说明及设置引导只交给当前展示层。
/// 原生入口与以后的桥方法 `perm.request` 都只调 `request`；业务代码不直接调系统授权接口。
@MainActor
final class AppPermissions: ObservableObject {
    static let fileName = "permission-throttle.json"

    static func make() -> AppPermissions {
        #if DEBUG
        if let fixture = DebugFakeShare.permissionFixture() {
            return fixture
        }
        #endif
        return AppPermissions()
    }

    /// 用途说明（iOS：先出一屏说明，用户点【继续】后立刻弹系统框）。
    struct Rationale: Identifiable {
        let id = UUID()
        let purposeKey: String
        let continueKey: String
    }

    /// 引导去系统设置（永久拒绝、节流期内）。
    struct SettingsGuide: Identifiable {
        let id = UUID()
        let messageKey: String?
        let buttonKey: String
    }

    @Published private(set) var rationale: Rationale?
    @Published private(set) var settingsGuide: SettingsGuide?

    private var requester: PermissionRequester?
    private var rationaleContinuation: CheckedContinuation<Void, Never>?
    /// 系统状态的只读查询（测试替身注入）。
    var statusReader: (String) async -> String = PermissionSystem.status

    private var requesting = false
    private var liveRequest: UUID?
    private(set) var previewID: UUID?
    private let goToSettings: () -> Void

    init(file: ClientFile = ClientFile(name: AppPermissions.fileName),
         status: @escaping (String) async -> String = PermissionSystem.status,
         systemRequest: @escaping (String) async -> String = PermissionSystem.request,
         goToSettings: @escaping () -> Void = {
             if let url = URL(string: UIApplication.openSettingsURLString) {
                 UIApplication.shared.open(url)
             }
         }) {
        self.goToSettings = goToSettings
        statusReader = status
        requester = PermissionRequester(
            readFile: file.read,
            writeFile: file.write,
            clock: { Int64(Date().timeIntervalSince1970 * 1000) },
            platform: ClientPlatform.ios.rawValue,
            status: status,
            showRationale: { [weak self] purpose, continueKey in
                await self?.presentRationale(purpose: purpose, continueKey: continueKey)
            },
            systemRequest: systemRequest,
            showSettingsGuide: { [weak self] message, button in
                self?.settingsGuide = SettingsGuide(messageKey: message, buttonKey: button)
            }
        )
    }

    /// 申请一项权限（push / photos）。
    func request(
        _ permission: String,
        fromSettingsEntry: Bool = false,
        purposeShown: Bool = false,
        isValid: () -> Bool = { true }
    ) async -> PermissionResult {
        guard let requester else {
            return PermissionResult.unavailable(permission)
        }
        // 同一时间只能有一张用途说明。后到的操作不得替用户点掉前一张说明。
        guard !requesting, settingsGuide == nil, !Task.isCancelled else {
            return PermissionResult(permission: permission, resultRaw: PermissionResultRaw.cancelled)
        }
        requesting = true
        let id = UUID()
        liveRequest = id
        defer {
            liveRequest = nil
            requesting = false
        }
        return await requester.request(
            permission: permission, fromSettingsEntry: fromSettingsEntry, purposeShown: purposeShown,
            isValid: { self.liveRequest == id && !Task.isCancelled && isValid() }
        )
    }

    /// 某项权限此刻的系统状态（只查不申请、不改节流；APP-12 隐私中心「系统权限」一节、通知引导条与通知设置用）。
    func status(_ permission: String) async -> String {
        await statusReader(permission)
    }

    /// PermissionRequester 记下的最近被拒时刻（只读；G28）。
    func deniedAt(_ permission: String) -> Int64? {
        requester?.deniedAt(permission)
    }

    /// 按钮只消费它所展示的那一份说明。系统关闭、切页、任务取消均不能代替用户点【继续】。
    func continueFromRationale(_ id: UUID) {
        finishRationale(id, proceed: true)
    }

    func cancelRationale(_ id: UUID) {
        finishRationale(id, proceed: false)
    }

    private func finishRationale(_ id: UUID, proceed: Bool) {
        guard rationale?.id == id else { return }
        if !proceed {
            liveRequest = nil
        }
        rationale = nil
        let pending = rationaleContinuation
        rationaleContinuation = nil
        pending?.resume()
    }

    func openSettings(_ id: UUID) {
        guard settingsGuide?.id == id else { return }
        settingsGuide = nil
        goToSettings()
    }

    func dismissSettingsGuide(_ id: UUID) {
        guard settingsGuide?.id == id else { return }
        settingsGuide = nil
    }

    /// 全屏预览和主导航使用同一个权限入口。展示层变化后，不把上层未完成的说明带回下层。
    func showPreview(_ id: UUID) {
        guard previewID != id else { return }
        invalidatePresentation()
        previewID = id
    }

    func leave(_ id: UUID?) {
        guard previewID == id else { return }
        invalidatePresentation()
        previewID = nil
    }

    private func invalidatePresentation() {
        liveRequest = nil
        if let rationale {
            cancelRationale(rationale.id)
        }
        if let settingsGuide {
            dismissSettingsGuide(settingsGuide.id)
        }
    }

    private func presentRationale(purpose: String, continueKey: String?) async {
        let prompt = Rationale(purposeKey: purpose, continueKey: continueKey ?? PermissionTextKeys.continueButton)
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                rationaleContinuation = continuation
                rationale = prompt
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelRationale(prompt.id)
            }
        }
    }
}

/// 字典里还没有的权限引导文案（草稿）。TODO(N-21): 「去设置」引导的取消按钮键 BR-TEXT-14 表 D 未登记。
enum PermissionDraftTexts {
    static let cancel = "取消"
}

extension PermissionResult {
    static func unavailable(_ permission: String) -> PermissionResult {
        PermissionResult(permission: permission, resultRaw: PermissionResultRaw.unavailable)
    }
}
