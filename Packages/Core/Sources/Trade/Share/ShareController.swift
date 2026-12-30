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
    static let group = "share"

    @Published public private(set) var phase: Phase = .generating
    @Published public private(set) var materials: ShareMaterials?
    @Published public private(set) var selection = ShareSelection(count: 0)
    @Published public private(set) var copy: ShareCopyDraft?
    /// 正在编辑文案（编辑期间勾选、复制、分享都不可用）。
    @Published public private(set) var editing = false
    /// nil 表示未改动。空串也是有效草稿，不能用空串表示放弃。
    @Published private var draftHead: String?
    /// 编辑后改勾选、等确认的那一段（ProductShareEditOverwriteConfirm-v2）。
    @Published public private(set) var pendingOverwrite: ShareCopyPart?
    /// 大图预览打开时的当前格（nil = 没打开）。
    @Published public private(set) var previewIndex: Int?
    /// 等系统分享面板接手的内容（面板关掉后清空）。
    @Published public private(set) var handoff: ShareHandoffRequest?
    /// 最近一次系统分享面板的结局（只记录，不改页面）。
    public private(set) var lastHandoffOutcome: ShareHandoffOutcome?

    public let images: ShareImageStore
    public let request: Request
    /// 本页此刻的幂等键。
    public private(set) var idempotencyKey: String

    private let calls: TradeCalls
    private let keyGenerator: () -> String
    private let ownershipNow: @MainActor () -> RequestOwnership?
    let fallbackBasis: (Bool) -> String
    private let files: ShareHandoffFiles
    /// 页面接收商品、来源链接的同一刻固定归属。重新授权后的新键也沿用它。
    private let ownership: RequestOwnership?
    /// 上次是会按原键重放的明确拒绝，下一次允许生成时要换键。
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
        sourceOwner: RequestOwnership? = nil,
        fallbackBasis: @escaping (Bool) -> String = { _ in "" },
        files: ShareHandoffFiles = .cachesDefault()
    ) {
        self.request = request
        calls = TradeCalls(api: api)
        self.images = images
        self.keyGenerator = keyGenerator
        self.ownershipNow = ownershipNow
        ownership = sourceOwner ?? ownershipNow()
        self.fallbackBasis = fallbackBasis
        self.files = files
        idempotencyKey = keyGenerator()
        images.isCurrent = { [weak self] in self?.ownerMatches == true }
        images.validateOwner = { [weak self] in self?.checkPageOwner() == true }
        images.onLoaded = { [weak self] index in
            self?.imageLoaded(index)
        }
    }

    // MARK: - 生成

    /// 进页生成（只在第一次调用时发；重复调用合并）。
    public func start() {
        guard checkPageOwner(), !started else { return }
        started = true
        send()
    }

    /// 失败后的【重试】（生成中不可重复发）。
    public func retry() {
        guard checkPageOwner(), case let .failed(reason) = phase, reason.canRetry else { return }
        send()
    }

    /// 页面只接受同一次授权失败对应的操作。原页面被覆盖、换号或已开始生成后，旧回调不能重放。
    public func acceptsAuthorization(_ code: Int) -> Bool {
        checkPageOwner() && phase == .failed(.authRequired(code: code))
    }

    /// App 已核实授权来自本页的主动操作和同一授权管理页的刷新，仍须核实平台与本次归属。
    public func resumeAfterAuthorization(_ code: Int, confirmed row: AuthManageRow) {
        guard acceptsAuthorization(code), row.platform == request.platform, row.authorized, !row.blocked else { return }
        send()
    }

    /// 明确拒绝会取代旧的授权引导。冲突由原页解释原因，允许用户更换平台账号。
    public func authorizationRefused(_ code: Int, refusal: AuthorizationRefusal) {
        guard acceptsAuthorization(code) else { return }
        switch refusal {
        case .blocked:
            fail(.refused(code: 30153, reason: nil), renew: true)
        case let .unavailable(reasonCode):
            fail(.refused(code: reasonCode, reason: TradeConstants.authUnavailable), renew: true)
        case .conflict:
            break
        }
    }

    /// 页面出栈：作废在途请求与图片加载，删掉本页写过的临时文件；之后的回包一律丢弃。
    public func leave() {
        guard !left else { return }
        left = true
        cancelEdit()
        pendingOverwrite = nil
        previewIndex = nil
        handoff = nil
        selection = ShareSelection(count: 0)
        copy = nil
        materials = nil
        calls.cancel()
        images.cancel()
        if let lastBatch {
            files.remove(batch: lastBatch)
        }
        lastBatch = nil
    }

    private func send() {
        if renewKey {
            idempotencyKey = keyGenerator()
            renewKey = false
        }
        attempt += 1
        let mine = attempt
        phase = .generating
        let call = ApiCall(
            operationId: ShareOperations.createShare, body: request.body, idempotencyKey: idempotencyKey
        )
        Task { @MainActor [weak self] in
            guard let self, mine == attempt, checkPageOwner() else { return }
            let result = await calls.send(call, group: Self.group, expected: ownership)
            guard mine == attempt, checkPageOwner() else { return }
            settle(result)
        }
    }

    private func settle(_ result: ApiResult) {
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
            if [LocalRejectReason.accountMismatch, LocalRejectReason.sessionChanged, LocalRejectReason.sessionCleared]
                .contains(reason) {
                invalidateOwner()
            } else {
                fail(.unavailable(code: nil, reason: reason), renew: false)
            }
        case let .transportFailure(kind, _, _, _):
            fail(.unavailable(code: nil, reason: kind), renew: false)
        case .sessionCleared:
            invalidateOwner()
        case .abandoned, .sessionNotSaved:
            fail(.unavailable(code: nil, reason: nil), renew: true)
        }
    }

    private func failServer(_ code: Int, data: Data?) {
        let reason = TJSON.string(TJSON.parse(data)?["reason"])
        if code == 30413 {
            onMinor()
        }
        if ShareOperations.requiresAuthorization(code, platform: request.platform), reason != "auth_unavailable" {
            fail(.authRequired(code: code), renew: true)
        } else if (30000..<40000).contains(code) {
            fail(.refused(code: code, reason: reason), renew: true)
        } else {
            fail(.unavailable(code: code, reason: reason), renew: false)
        }
    }

    /// 推荐默认：第 1 格加载成功、用户还没动过选图时默认选中它（ProductShare-v2 默认有选中的图）。
    private func imageLoaded(_ index: Int) {
        guard checkEditorOwner(), index == 0, !selectionTouched, selection.isEmpty else { return }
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
        cancelEdit()
        pendingOverwrite = nil
        phase = .ready
        images.load(parsed.materials)
    }
}

// MARK: - 选图（F5）

public extension ShareController {
    /// 勾选 / 取消一格（网格与预览共用）。还没加载成功的图不能选（交给系统的必须是本页显示的那份字节）。
    func toggleImage(_ index: Int) {
        guard checkEditorOwner(), selection.contains(index) || images.isLoaded(index) else { return }
        selectionTouched = true
        selection.toggle(index)
    }

    /// 【全选】：按网格顺序补上还没选、已加载成功的。
    func selectAll() {
        guard checkEditorOwner() else { return }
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
        guard checkEditorOwner(), !editing, let materials, let copy, !part.isFixed, materials.parts[part] != nil
        else { return }
        if copy.isEdited || hasDraft {
            pendingOverwrite = part
        } else {
            self.copy?.toggle(part, in: materials)
        }
    }

    /// 确认覆盖：按勾选重新生成文案（编辑不保留）。
    func confirmOverwrite() {
        guard checkEditorOwner(), let part = pendingOverwrite, let materials else { return }
        pendingOverwrite = nil
        cancelEdit()
        copy?.dropEdit()
        copy?.toggle(part, in: materials)
    }

    /// 取消覆盖：编辑与勾选都不变。
    func cancelOverwrite() {
        pendingOverwrite = nil
    }

    /// 换号或重新登录后立即撤下旧预览，之前的编辑回调也不能再写入。
    @discardableResult
    func checkEditorOwner() -> Bool {
        checkPageOwner() && phase == .ready
    }

    var ownerMatches: Bool {
        !left && ownershipNow() == ownership
    }

    private func checkPageOwner() -> Bool {
        guard !left else { return false }
        guard ownerMatches else {
            invalidateOwner()
            return false
        }
        return true
    }

    private func invalidateOwner() {
        leave()
        phase = .sessionChanged
    }

    var hasDraft: Bool {
        draftHead != nil && ownerMatches
    }

    var editBuffer: String {
        get {
            guard editing, ownerMatches, let materials, let copy else { return "" }
            return draftHead ?? copy.head(materials)
        }
        set {
            guard editing, checkEditorOwner(), let materials, let copy else { return }
            draftHead = newValue == copy.head(materials) ? nil : newValue
        }
    }

    func beginEdit() {
        guard checkEditorOwner(), !editing, handoff == nil, pendingOverwrite == nil, previewIndex == nil else { return }
        editing = true
    }

    /// 收起编辑窗口只保留相对上次完成的修改，不改对外文案。
    func pauseEdit() {
        guard editing, checkEditorOwner() else { return }
        editing = false
    }

    func finishEdit() {
        guard editing, checkEditorOwner(), let materials else { return }
        if let draftHead {
            copy?.commitEdit(draftHead, in: materials)
        }
        cancelEdit()
    }

    func cancelEdit() {
        editing = false
        draftHead = nil
    }

    // MARK: - 大图预览（F4）

    /// 点格子打开预览（只改本地状态，不发请求）。
    func openPreview(_ index: Int) {
        guard checkEditorOwner(), !editing, index >= 0, index < selection.count else { return }
        previewIndex = index
    }

    /// 预览里左右滑到另一格。
    func showPreview(_ index: Int) {
        guard checkEditorOwner(), previewIndex != nil, index >= 0, index < selection.count else { return }
        previewIndex = index
    }

    func closePreview() {
        previewIndex = nil
    }

    func moveImage(_ index: Int, by offset: Int) {
        guard checkEditorOwner(), !editing, handoff == nil else { return }
        selection.move(index, by: offset)
    }

    // MARK: - 系统分享（F6）

    /// 用户点【分享】：把已选图片（勾选先后）的本页字节写成临时文件，连同当前文案交给系统面板。没选图只交文字。
    /// 返回 false = 这次没有交接（不可用、面板已开、写文件失败）。
    @discardableResult
    func startHandoff() -> Bool {
        guard checkEditorOwner(), handoff == nil, let recipient else { return false }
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
        guard checkEditorOwner(), handoff?.id == id else { return }
        handoff = nil
        lastHandoffOutcome = outcome
    }
}
