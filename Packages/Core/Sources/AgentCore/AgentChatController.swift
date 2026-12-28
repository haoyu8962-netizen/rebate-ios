import Combine
import CouliNetwork
import Foundation
import ProductSearch

@MainActor
public final class AgentChatController: ObservableObject {
    @Published public internal(set) var messages: [ChatMessage] = []
    @Published public internal(set) var suggestions: [ChatSuggestion] = []
    @Published public internal(set) var busy = false
    @Published public internal(set) var sending = false
    @Published public internal(set) var expired = false
    @Published public internal(set) var unavailable = false
    @Published public internal(set) var needsConsent = false
    /// 用户点过【暂不使用】，或同意没登记上：页面只留说明与【重新同意】（BR-ID-14），登记成功后才清掉。
    @Published public internal(set) var consentDeclined = false
    @Published public internal(set) var context: AgentContext?
    @Published public internal(set) var problem: String?
    @Published public internal(set) var offerSearch = false
    @Published public internal(set) var searchTerm: String?
    @Published public internal(set) var quotaReset: Date?
    @Published public internal(set) var quotaAction: String?
    @Published public internal(set) var requireNewConversation = false
    var recoveryID: String?
    public var waitingForReply: Bool {
        problem == "error.30506"
    }

    @Published public internal(set) var toolStatus: String?
    /// 回看时保留已结束工具的展示行，回到底部后再折叠。
    @Published public internal(set) var deferredToolStatuses: [String] = []
    public var deferredToolStatus: String? {
        deferredToolStatuses.last
    }

    @Published public internal(set) var earlier: String?
    @Published public var draft = ""
    @Published public internal(set) var reported = Set<String>()
    @Published public internal(set) var feedbackStatus: [String: Bool] = [:]
    var inFlightActions = Set<String>()
    public weak var productSession: ProductSession?
    public var onBlockedGuide: (@MainActor (String) -> Void)?
    public var onStreamDiagnostic: (@MainActor (AgentStreamDiagnostic) -> Void)?
    private var blockedGuides = Set<GuideID>()
    public private(set) var availability: AgentAvailability

    // 展示文案只随配置更新，不改变这次请求的身份或同意版本。
    public func updatePresentation(_ value: AgentAvailability) {
        guard !invalid, value.available == availability.available,
              value.consentVersion == availability.consentVersion else { return }
        availability = value
    }

    let remote: AgentServing
    var session: String?
    @Published var runID: String?
    public var canStop: Bool {
        sending && runID != nil && !invalid
    }

    var opening: Task<Void, Never>?
    // 只随对话清空轮换。发消息会增加请求代次，但用户仍可停在原来的位置。
    public private(set) var readingGeneration = UUID()
    public private(set) var readingOffset: CGFloat?
    public private(set) var readingAnchor: (message: ChatMessage.ID, relativeTop: CGFloat)?
    var generation = 0
    var invalid = false
    var awaitingPermission = false
    /// 刚登记完同意、正在恢复对话：这时再被拒不连着弹第二次。
    var settlingConsent = false
    var opened = false
    /// 还在路上的【暂不使用】记录。换对话、换身份都不取消它。
    var declining: Task<Void, Never>?
    var pending: Outgoing?
    var transmission: Task<Void, Never>?

    struct Outgoing {
        let id: String
        let text: String
        let body: String
    }

    public convenience init(
        client: ApiClient, owner: RequestOwnership, availability: AgentAvailability, context: AgentContext? = nil
    ) {
        self.init(remote: AgentRemote(client: client, owner: owner), availability: availability, context: context)
    }

    init(remote: AgentServing, availability: AgentAvailability, context: AgentContext? = nil) {
        self.remote = remote
        self.availability = availability
        self.context = context
        unavailable = !availability.available
    }

    var canStart: Bool {
        !busy && !invalid && !unavailable && !needsConsent && !Task.isCancelled
    }

    func current(_ epoch: Int) -> Bool {
        generation == epoch && !invalid && !Task.isCancelled
    }

    static func dictionary(_ data: Data?) -> [String: Any]? {
        guard let data else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func encode(_ body: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // 用户从详情页再次进入时带入上下文。已有未确认发送或正在生成时保持原请求不变。
    public func setEntryContext(_ value: AgentContext) {
        guard canStart, pending == nil, !expired else { return }
        context = value
    }

    public func clearContext() {
        guard !busy, !needsConsent else { return }
        context = nil
        pending = nil
    }

    public func newConversation() {
        guard canStart else { return }
        reset()
        opened = true
    }

    // 退出账号或撤回同意时旧页面不能再读写上一位用户的数据。
    public func invalidate() {
        invalid = true
        reset()
    }

    func reset() {
        readingGeneration = UUID()
        readingOffset = nil
        readingAnchor = nil
        deferredToolStatuses = []
        generation += 1
        opening?.cancel()
        opening = nil
        transmission?.cancel()
        remote.cancelReply()
        transmission = nil
        runID = nil
        session = nil
        pending = nil
        context = nil
        earlier = nil
        draft = ""
        messages = []
        reported = []
        blockedGuides = []
        feedbackStatus = [:]
        suggestions = []
        problem = nil
        recoveryID = nil
        offerSearch = quotaReset != nil
        searchTerm = nil
        requireNewConversation = false
        toolStatus = nil
        expired = false
        sending = false
        busy = false
        needsConsent = false
    }

    public func submit(_ raw: String) async {
        refreshQuota()
        guard canStart, !expired, !waitingForReply, !requireNewConversation, quotaReset == nil else { return }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.unicodeScalars.count <= 500 else {
            problem = "agent.too_long"
            return
        }
        // 未知是否受理时，用户仍然提交相同内容就沿用同一个编号。
        if pending?.text != text {
            let id = UUID().uuidString
            var object: [String: Any] = ["client_msg_id": id, "text": text]
            if let context {
                object["context"] = context.values
            }
            guard let body = Self.encode(object) else { return }
            pending = Outgoing(id: id, text: text, body: body)
        }
        guard let pending else { return }
        draft = text
        problem = nil
        offerSearch = false
        searchTerm = nil
        recoveryID = nil
        if awaitingPermission {
            requestPermission()
        } else {
            await start(pending, afterConsent: false)
        }
    }

    func start(_ outgoing: Outgoing, afterConsent: Bool) async {
        guard canStart else { return }
        generation += 1
        let epoch = generation
        deferredToolStatuses = []
        busy = true
        sending = true
        suggestions = []
        let task = Task { [weak self] in
            guard let self, current(epoch) else { return }
            if session == nil {
                let result = await remote.request(ApiCall(operationId: "createAgentSession"))
                guard current(epoch) else { return }
                guard case let .success(data, _, _) = result,
                      let id = Self.dictionary(data)?["session_id"] as? String, !id.isEmpty else {
                    rejected(result, interactive: true, afterConsent: afterConsent)
                    return
                }
                session = id
                opened = true
            }
            if let session, current(epoch) {
                await receive(outgoing, session: session, epoch: epoch, afterConsent: afterConsent)
            }
        }
        transmission = task
        await task.value
        guard generation == epoch else { return }
        remote.cancelReply()
        transmission = nil
        busy = false
        sending = false
        runID = nil
        toolStatus = nil
    }

    public func stop() async {
        // 受理帧以前尚无可取消的服务端轮次，不能只断开本地流。
        guard canStop, let run = runID else { return }
        generation += 1
        runID = nil
        transmission?.cancel()
        transmission = nil
        remote.cancelReply()
        sending = false
        suggestions = []
        toolStatus = nil
        if messages.last?.fromUser == false {
            messages[messages.count - 1].stopped = true
        }
        let epoch = generation
        let result = await remote.request(ApiCall(operationId: "cancelAgentRun", pathParams: ["run_id": run]))
        guard epoch == generation else { return }
        switch result {
        case .success: break
        case .failure(30505, _, _, _, _, _):
            if let session {
                await loadPage(session: session, epoch: epoch)
            }
        default: problem = "agent.action_failed"
        }
        guard epoch == generation else { return }
        busy = false
    }
}

extension AgentChatController {
    func rejected(_ result: ApiResult, interactive: Bool, afterConsent: Bool = false) {
        if case let .failure(code, _, data, _, _, _) = result {
            switch code {
            case 10004 where Self.dictionary(data)?["consent_type"] as? String == "ai_third_party":
                consentRejected(afterConsent: afterConsent)
                return
            case 30501: unavailable = true
            case 30502:
                exhausted(Self.dictionary(data) ?? [:])
                return
            case 30503, 30506:
                problem = "error.\(code)"
                return
            case 30504: expired = true
            case 50001 where interactive:
                requireNewConversation = true
            case 50302:
                offerSearch = true
                problem = "error.50302"
                return
            default: break
            }
        }
        problem = "agent.action_failed"
    }
}

extension AgentChatController {
    private struct GuideID: Hashable {
        let message: String
        let card: String
    }

    /// 只在本会话接收有效帧或整页历史之后记一次，刷新、重连、视图重建都不重记。
    func reportBlockedGuide(_ card: ChatCard, message: String) {
        guard let route = card.blockedGuide, let onBlockedGuide,
              blockedGuides.insert(GuideID(message: message, card: card.id)).inserted else { return }
        onBlockedGuide(route)
    }

    func reportBlockedGuides(in page: [ChatMessage]) {
        for message in page {
            for card in message.cards where card.blockedGuide != nil {
                reportBlockedGuide(card, message: message.id)
            }
        }
    }
}

public extension AgentChatController {
    /// nil 跟随最新消息，0 是正在读开头。仅在内存记录几何位置和消息 ID。
    func rememberReadingOffset(
        _ offset: CGFloat?, for message: ChatMessage.ID, generation: UUID, relativeTop: CGFloat? = nil
    ) {
        guard generation == readingGeneration, !invalid,
              messages.last?.id == message || messages.contains(where: { $0.id == message }) else { return }
        if let offset, !offset.isFinite || offset < 0 {
            return
        }
        guard relativeTop?.isFinite != false else { return }
        readingOffset = offset
        readingAnchor = offset == nil ? nil : relativeTop.map { (message, $0) }
        if offset == nil, deferredToolStatus != nil {
            deferredToolStatuses = []
        }
    }
}

extension AgentChatController {
    func discardMissingReadingAnchor() {
        guard let readingAnchor, !messages.contains(where: { $0.id == readingAnchor.message }) else { return }
        self.readingAnchor = nil
        readingOffset = nil
        deferredToolStatuses = []
    }
}
