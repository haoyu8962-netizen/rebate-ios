import Clipboard
import Foundation
import UIKit

enum ClipboardReadResult: Equatable, Sendable {
    case text(String)
    case empty
    case denied
    case unavailable
}

@MainActor
protocol AutomaticClipboardReader: AnyObject {
    func readText(_ completion: @escaping @MainActor (ClipboardReadResult) -> Void) -> Progress?
}

extension UIKitSystemClipboard: AutomaticClipboardReader {
    /// 系统自行决定是否需要授权。只请求文本，不加载图像、文件或富文本，也不尝试模拟用户点击。
    func readText(_ completion: @escaping @MainActor (ClipboardReadResult) -> Void) -> Progress? {
        let providers = UIPasteboard.general.itemProviders
        guard let item = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else {
            // 拿不到 provider 无法断定是空剪贴板还是系统选择不提供内容。
            completion(providers.isEmpty ? .unavailable : .empty)
            return nil
        }
        return item.loadObject(ofClass: NSString.self) { object, error in
            let answer = Self.result(text: object as? String, error: error)
            Task { @MainActor in completion(answer) }
        }
    }

    nonisolated static func result(text: String?, error: Error?) -> ClipboardReadResult {
        if let error = error as NSError? {
            return error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError ? .denied : .unavailable
        }
        guard let text else { return .unavailable }
        return text.isEmpty ? .empty : .text(text)
    }
}

/// 只在系统审批期间短暂保留本轮返回值，任务取消即释放。没有持久化、日志或跨页转发。
@MainActor
final class AutomaticClipboardTask {
    let id: Int64
    let round: Int64
    let screen: Int64
    let origin: String
    let session: UInt64
    let network: UInt64
    let changeCount: Int
    var read: Progress?
    var response: ClipboardReadResult?
    var request: Task<Void, Never>?
    var filtered: [ClipboardCandidate] = []
    let owner = OwnerBox()

    init(_ app: AppClipboard) {
        id = app.counter
        round = app.watcher.round
        screen = app.screenGen
        origin = app.currentOrigin()
        session = app.deps.sessionGeneration()
        network = app.deps.networkEpoch()
        changeCount = app.system.changeCount
    }

    func cancel() {
        owner.set(OwnerBox.Snapshot())
        read?.cancel()
        request?.cancel()
        read = nil
        response = nil
        request = nil
        filtered = []
    }
}

@MainActor
final class ClipboardWindowState {
    var reader: (any AutomaticClipboardReader)?
    var active = false
    var page: UUID?
    var focused = false
    var interactive = false
    var modal = false
    var homePopup = false
    var task: AutomaticClipboardTask?
    var bridge: ClipboardBridgeRead?
    var resultID: Int64?
    var deniedAt: Int64?
}

#if DEBUG
/// 仅与本机假服务配套。测试开关只能选择固定样例，不能从参数传入任意剪贴板正文。
@MainActor
final class DebugAutomaticClipboardReader: AutomaticClipboardReader {
    private let answer: ClipboardReadResult

    init(_ answer: ClipboardReadResult) {
        self.answer = answer
    }

    static var sampleID: UUID? {
        UserDefaults.standard.string(forKey: "CouliClipboardImportCase").flatMap(UUID.init(uuidString:))
    }

    static func fixture() -> DebugAutomaticClipboardReader? {
        guard ProcessInfo.processInfo.arguments.contains(DebugFakeLoginServer.launchArgument) else { return nil }
        // 测试之间换样例，同一用例内重启仍用相同内容。保留真实的自动识别去重记录。
        let sample = sampleID
        switch UserDefaults.standard.string(forKey: "CouliClipboardImportFixture") {
        case "product":
            let suffix = sample.map { "?tk=" + $0.uuidString } ?? ""
            return DebugAutomaticClipboardReader(.text("https://e.tb.cn/h.Demo01" + suffix))
        case "invite":
            let suffix = sample.map { " " + $0.uuidString } ?? ""
            return DebugAutomaticClipboardReader(.text("邀请码 K7M2QX" + suffix))
        case "unavailable": return DebugAutomaticClipboardReader(.unavailable)
        default: return nil
        }
    }

    func readText(_ completion: @escaping @MainActor (ClipboardReadResult) -> Void) -> Progress? {
        completion(answer)
        return nil
    }
}
#endif
