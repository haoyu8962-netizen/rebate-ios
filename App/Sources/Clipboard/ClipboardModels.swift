import Clipboard
import Foundation
import Login

/// 首页的商品提示条（HomeClipboard；界面状态，不含剪贴板原文）。邀请提示条（HomeClipboardInvite）在用户点了系统粘贴控件、本地分类后
/// 才出现，是 `ClipboardResult.inviteConfirm`（G07）。
struct ClipboardPrompt: Equatable {
    let id: Int64
}

/// parse 或手动粘贴之后要在发起页上显示的东西（只在发起页仍是当前页时显示）。每次发布新编号（共性第 26 条），按钮回调按编号核对。
struct ClipboardResult {
    enum Kind {
        /// 轻提示（30131、42901、5xxxx 带 trace6）。
        case notice(String)
        /// 30132：error.30132 加【用商品名搜索】，预填「」内或首行（G10、BR-TEXT-14）。
        case unrecognized(String, prefill: String?)
        /// 单条停购提示或多条结果：当前页弹层按搜索卡样式列出（G09）；行内 error_code 逐条按码处理（共性第 5 条）。
        case cardList([ParseRow], traceId: String?)
        /// 网络失败（可重试的传输失败：timeout / disconnect / no_envelope）：提示 +【重试】（HomeClipboardResults-v3 ⑤），重试用本次已提取的片段。
        case networkFailed(String, retry: ParseRetry)
        /// 只有邀请内容：游客确认后只在本机暂存，符合补填条件的会员确认后提交。
        case inviteConfirm(code: String)
    }

    let id: Int64
    let origin: String
    let kind: Kind
    var inviteContext: InviteConfirmation?
}

/// 一次 parse 的上传片段（本地抽出的最小候选，不是剪贴板原文）与「」标题：只随网络失败结果留在内存，供【重试】。
struct ParseRetry {
    let upload: String
    let title: String?
    var source: ParseSource = .normal

    /// X-74：搜索请求的每一行都是独立候选。部分命中或重试只返回一件也保留列表上下文。
    var prefersSheet: Bool {
        source == .disabledSearch || source == .automatic || (source == .searchField && upload.contains("\n"))
    }
}

enum ParseSource {
    case automatic
    case normal
    case searchField
    case disabledSearch
}

/// 主线程在每个变化出口整体替换的不可变归属快照（共性第 12 条）；网络线程的归属核对只读它，不碰界面状态与集合。
final class OwnerBox: @unchecked Sendable {
    struct Snapshot {
        var manual: Int64 = 0
        var screen: Int64 = 0
        var origin = ""
        var foreground = false
        var overlayClear = true
        var consented = false
    }

    private let lock = NSLock()
    private var value = Snapshot()

    func set(_ next: Snapshot) {
        lock.withLock { value = next }
    }

    func owns(manual: Int64, screen: Int64, origin: String) -> Bool {
        let snap = lock.withLock { value }
        return snap.manual == manual && snap.screen == screen && snap.origin == origin && snap.foreground
            && snap.overlayClear && snap.consented
    }
}

/// 进程内的商品卡种子（G09）：parse 只有 1 张卡时以这张卡打开 ProductDetail，详情与购买沿用 parse 卡的 link_id（路由参数只有 platform、
/// product_key、item_ref）。种子按路由目的地认领一次；页面出栈或进程结束即丢弃，不持久化。
@MainActor
final class ProductSeeds {
    private var claimed: [UUID: [String: Any]] = [:]

    /// 只在路由已打开并取得新目的地后登记。跳转失败不得给下一次同号商品留下旧链接。
    func put(_ id: UUID, card: [String: Any]) {
        claimed[id] = card
    }

    func claim(_ id: UUID, productKey: String, platform: String? = nil) -> [String: Any]? {
        guard let seed = claimed[id], seed["product_key"] as? String == productKey,
              platform == nil || seed["platform"] as? String == platform else { return nil }
        return seed
    }

    func retain(_ alive: Set<UUID>) {
        claimed = claimed.filter { alive.contains($0.key) }
    }
}
