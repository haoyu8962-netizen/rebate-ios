import CouliNetwork
import Foundation

/// 分享商品页 ProductShare 的执行器（APP-13s；规格 app-product-share，跨页规则 shopping-flow §3「同一分享页」）。一个页面实例一个：
/// - 进页即调 createShare；本实例持有一个幂等键。本页重试（含回包丢失、结果未明）沿用原键；服务端会按键原样重放的明确拒绝（3xxxx，
///   含 30101 / 30111 授权）之后再试换新键（契约：授权后重新请求是新请求）；退出后再进是新实例、新键。
/// - 只接受当前账号 + 当前页面实例 + 当前这次请求的回包：请求带固定归属交网络层比较（换号零发送），回包到达再比一次归属与请求序号，
///   迟到的旧回包、离开后的回包一律丢弃。
/// - 选图、文案勾选与编辑、大图预览、系统分享都只改本地状态，复用这一次生成的物料（同一个 link），不再发请求。
@MainActor
public final class ShareController: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case generating
        case failed(ShareFailure)
        case ready
    }

    /// 生成失败的分类（页面据此选文案与按钮）。
    public enum ShareFailure: Equatable, Sendable {
        /// 30101 / 30111：先完成平台授权；之后的重试用新键。
        case authRequired(code: Int)
        /// 服务端明确拒绝（3xxxx 等；同键会被原样重放，重试换新键）。
        case refused(code: Int, reason: String?)
        /// 暂时失败或结果未明（5xxxx、42901、传输失败、本地拒绝、回包解析不了）：本页重试沿用原键。
        case unavailable(code: Int?, reason: String?)
    }

    /// 本页的请求参数（路由参数 + 详情交来的 item_ref；整页固定，同键同体）。
    public struct Request: Equatable, Sendable {
        public let platform: String
        public let productKey: String
        public let itemRef: String?
        public let sourceLinkId: String?

        public init(platform: String, productKey: String, itemRef: String? = nil, sourceLinkId: String? = nil) {
            self.platform = platform
            self.productKey = productKey
            self.itemRef = itemRef
            self.sourceLinkId = sourceLinkId
        }

        /// 请求体（键排序的稳定字节；同一个键重试发同一份）。
        var body: String {
            var fields: TradeObject = ["platform": platform, "product_key": productKey]
            if let itemRef, !itemRef.isEmpty {
                fields["item_ref"] = itemRef
            }
            if let sourceLinkId, !sourceLinkId.isEmpty {
                fields["source_link_id"] = sourceLinkId
            }
            return TJSON.encode(fields)
        }
    }

    static let group = "share"

    @Published public private(set) var phase: Phase = .generating
    @Published public private(set) var materials: ShareMaterials?
    @Published public private(set) var selection = ShareSelection(count: 0)
    @Published public private(set) var copy: ShareCopyDraft?
    /// 正在编辑文案（编辑期间勾选、复制、分享都不可用）。
    @Published public private(set) var editing = false
    /// 编辑框里的文字（只在编辑期间有意义；【完成】才写入文案）。
    @Published public var editBuffer = ""
    /// 编辑后改勾选、等确认的那一段（ProductShareEditOverwriteConfirm-v2）。
    @Published public private(set) var pendingOverwrite: ShareCopyPart?
    /// 大图预览打开时的当前格（nil = 没打开）。
    @Published public private(set) var previewIndex: Int?
    /// 等系统分享面板接手的内容（面板关掉后清空）。
    @Published public private(set) var handoff: ShareHandoffRequest?
    /// 最近一次系统分享面板的结局（只记录，不改页面）。
    public private(set) var lastHandoffOutcome: ShareHandoffOutcome?

    public let images: ShareImageStore
    public let album = ShareAlbum()
    public let request: Request
    /// 本页此刻的幂等键。
    public private(set) var idempotencyKey: String

    private let calls: TradeCalls
    private let keyGenerator: () -> String
    private let ownershipNow: @MainActor () -> RequestOwnership?
    private let fallbackBasis: (Bool) -> String
    private let files: ShareHandoffFiles
    /// 这个键发出时固定的请求归属（换键时重新固定）。
    private var ownership: RequestOwnership?
    /// 下一次重试要换新键（上次是服务端会重放的明确拒绝，或归属已变）。
    private var renewKey = false
    public var onMinor: @MainActor () -> Void = {}
    private var attempt = 0
    private var started = false
    private var left = false
    /// 用户动过选图（之后不再给默认选中）。
    private var selectionTouched = false
    private var handoffSeq = 0
    private var lastBatch: String?

    /// - Parameters:
    ///   - ownershipNow: 此刻的请求归属（App 给 AppNetwork.ownershipNow）；nil = 不比较。
    ///   - fallbackBasis: default_text 里取不出口径句时按有券 / 无券补的句子（文案键 price_basis / price_basis.general）。
    public init(
        request: Request,
        api: TradeApi,
        images: ShareImageStore,
        keyGenerator: @escaping () -> String = { UUID().uuidString.lowercased() },
        ownershipNow: @escaping @MainActor () -> RequestOwnership? = { nil },
        fallbackBasis: @escaping (Bool) -> String = { _ in "" },
        files: ShareHandoffFiles = .cachesDefault()
    ) {
        self.request = request
        calls = TradeCalls(api: api)
        self.images = images
        self.keyGenerator = keyGenerator
        self.ownershipNow = ownershipNow
        self.fallbackBasis = fallbackBasis
        self.files = files
        idempotencyKey = keyGenerator()
        images.onLoaded = { [weak self] index in
            self?.imageLoaded(index)
        }
    }

    // MARK: - 生成

    /// 进页生成（只在第一次调用时发；重复调用合并）。
    public func start() {
        guard !started, !left else { return }
        started = true
        send()
    }

    /// 失败后的【重试】（生成中不可重复发）。
    public func retry() {
        guard !left, case .failed = phase else { return }
        if renewKey {
            idempotencyKey = keyGenerator()
            ownership = nil
            renewKey = false
        }
        send()
    }

    /// 页面出栈：作废在途请求与图片加载，删掉本页写过的临时文件；之后的回包一律丢弃。
    public func leave() {
        left = true
        calls.cancel()
        images.cancel()
        album.leave()
        if let lastBatch {
            files.remove(batch: lastBatch)
        }
        lastBatch = nil
    }

    private func send() {
        attempt += 1
        let mine = attempt
        phase = .generating
        if ownership == nil {
            ownership = ownershipNow()
        }
        let fixed = ownership
        let call = ApiCall(
            operationId: ShareOperations.createShare, body: request.body, idempotencyKey: idempotencyKey
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await calls.send(call, group: Self.group, expected: fixed)
            guard !left, mine == attempt else { return }
            settle(result, fixed: fixed)
        }
    }

    private func settle(_ result: ApiResult, fixed: RequestOwnership?) {
        if let fixed, ownershipNow() != fixed {
            // 回包到达时已换号 / 换会话：丢弃，重试按新归属、新键
            fail(.unavailable(code: nil, reason: LocalRejectReason.sessionChanged), renew: true)
            return
        }
        switch result {
        case let .success(data, _, _):
            guard let parsed = ShareMaterials.parse(data) else {
                fail(.unavailable(code: nil, reason: "invalid_response"), renew: false)
                return
            }
            ready(parsed)
        case let .failure(code, _, data, _, _, _):
            failServer(code, data: data)
        case let .localReject(reason):
            let changed = reason == LocalRejectReason.accountMismatch || reason == LocalRejectReason.sessionChanged
            fail(.unavailable(code: nil, reason: reason), renew: changed)
        case let .transportFailure(kind, _, _, _):
            fail(.unavailable(code: nil, reason: kind), renew: false)
        case .sessionCleared:
            fail(.unavailable(code: nil, reason: LocalRejectReason.sessionCleared), renew: true)
        case .abandoned, .sessionNotSaved:
            fail(.unavailable(code: nil, reason: nil), renew: true)
        }
    }

    private func failServer(_ code: Int, data: Data?) {
        let reason = TJSON.string(TJSON.parse(data)?["reason"])
        if code == 30413 {
            onMinor()
        }
        if code == ShareOperations.taobaoAuth || code == ShareOperations.pddAuth {
            fail(.authRequired(code: code), renew: true)
        } else if (30000..<40000).contains(code) {
            fail(.refused(code: code, reason: reason), renew: true)
        } else {
            fail(.unavailable(code: code, reason: reason), renew: false)
        }
    }

    /// 推荐默认：第 1 格加载成功、用户还没动过选图时默认选中它（ProductShare-v2 默认有选中的图）。
    private func imageLoaded(_ index: Int) {
        guard index == 0, !selectionTouched, selection.isEmpty, phase == .ready else { return }
        selection.toggle(0)
    }

    private func fail(_ failure: ShareFailure, renew: Bool) {
        if renew {
            renewKey = true
        }
        phase = .failed(failure)
    }

    private func ready(_ parsed: ShareMaterials) {
        materials = parsed
        selection = ShareSelection(count: parsed.materials.count)
        selectionTouched = false
        copy = ShareCopyDraft(materials: parsed)
        editing = false
        editBuffer = ""
        pendingOverwrite = nil
        phase = .ready
        images.load(parsed.materials)
    }
}

// MARK: - 选图（F5）

public extension ShareController {
    /// 勾选 / 取消一格（网格与预览共用）。还没加载成功的图不能选（交给系统的必须是本页显示的那份字节）。
    func toggleImage(_ index: Int) {
        guard phase == .ready, selection.contains(index) || images.isLoaded(index) else { return }
        selectionTouched = true
        selection.toggle(index)
    }

    /// 【全选】：按网格顺序补上还没选、已加载成功的。
    func selectAll() {
        guard phase == .ready else { return }
        selectionTouched = true
        selection.selectAll(selectable: images.isLoaded)
    }

    /// 全部格都已选（【全选】置灰）。
    var allSelected: Bool {
        !selection.order.isEmpty && selection.order.count == selection.count
    }

    // MARK: - 文案

    /// 勾选 / 取消一段。编辑过时先等确认（`pendingOverwrite`），确认才丢掉编辑并改勾选。
    func requestToggle(_ part: ShareCopyPart) {
        guard phase == .ready, !editing, let materials, let copy, !part.isFixed, materials.parts[part] != nil
        else { return }
        if copy.isEdited {
            pendingOverwrite = part
        } else {
            self.copy?.toggle(part, in: materials)
        }
    }

    /// 确认覆盖：按勾选重新生成文案（编辑不保留）。
    func confirmOverwrite() {
        guard let part = pendingOverwrite, let materials else { return }
        pendingOverwrite = nil
        copy?.dropEdit()
        copy?.toggle(part, in: materials)
    }

    /// 取消覆盖：编辑与勾选都不变。
    func cancelOverwrite() {
        pendingOverwrite = nil
    }

    func beginEdit() {
        guard phase == .ready, !editing, let materials, let copy else { return }
        editBuffer = copy.head(materials)
        editing = true
    }

    func finishEdit() {
        guard editing, let materials else { return }
        copy?.commitEdit(editBuffer, in: materials)
        editing = false
        editBuffer = ""
    }

    func cancelEdit() {
        guard editing else { return }
        editing = false
        editBuffer = ""
    }

    /// 当前完整文案（复制文案、系统分享用；编辑期间是编辑前的那份）。
    var text: String {
        guard let materials, let copy else { return "" }
        return copy.text(materials, fallbackBasis: fallbackBasis(materials.hasCoupon))
    }

    /// 末尾固定的几行（编辑时显示在锁定区）。
    var tailLines: [String] {
        guard let materials, let copy else { return [] }
        return copy.tailLines(materials, fallbackBasis: fallbackBasis(materials.hasCoupon))
    }

    /// 【只复制淘口令 / 只复制链接】与口令卡【复制】的内容：淘宝口令，没有口令时是分享短链。
    var code: String {
        materials.map { $0.tpwd ?? $0.shareUrl } ?? ""
    }

    /// 复制、分享可用（已生成、不在编辑）。
    var canAct: Bool {
        !left && phase == .ready && !editing && (ownership == nil || ownershipNow() == ownership)
    }

    // MARK: - 大图预览（F4）

    /// 点格子打开预览（只改本地状态，不发请求）。
    func openPreview(_ index: Int) {
        guard phase == .ready, index >= 0, index < selection.count else { return }
        previewIndex = index
    }

    /// 预览里左右滑到另一格。
    func showPreview(_ index: Int) {
        guard previewIndex != nil, index >= 0, index < selection.count else { return }
        previewIndex = index
    }

    func closePreview() {
        previewIndex = nil
    }

    var recipient: RecipientContent? {
        guard canAct, materials != nil else { return nil }
        return RecipientContent(text: text, selection: selection)
    }

    func moveImage(_ index: Int, by offset: Int) {
        guard canAct, handoff == nil else { return }
        selection.move(index, by: offset)
    }

    // MARK: - 系统分享（F6）

    /// 用户点【分享】：把已选图片（勾选先后）的本页字节写成临时文件，连同当前文案交给系统面板。没选图只交文字。
    /// 返回 false = 这次没有交接（不可用、面板已开、写文件失败）。
    @discardableResult
    func startHandoff() -> Bool {
        guard handoff == nil, let recipient else { return false }
        let data = recipient.order.compactMap { images.data($0) }
        guard data.count == recipient.order.count else { return false }
        handoffSeq += 1
        let batch = "h\(handoffSeq)-\(UUID().uuidString.lowercased())"
        let urls: [URL]
        do {
            urls = data.isEmpty ? [] : try files.write(data, batch: batch)
        } catch {
            files.remove(batch: batch)
            return false
        }
        if let lastBatch {
            files.remove(batch: lastBatch)
        }
        lastBatch = data.isEmpty ? nil : batch
        handoff = ShareHandoffRequest(id: handoffSeq, text: recipient.text, files: urls)
        return true
    }

    /// 系统面板关掉（完成或取消）：只清掉这次交接；选图、文案、预览一概不变，不提示。
    func finishHandoff(_ id: Int, outcome: ShareHandoffOutcome) {
        guard handoff?.id == id else { return }
        handoff = nil
        lastHandoffOutcome = outcome
    }
}
