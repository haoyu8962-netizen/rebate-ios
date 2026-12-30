import AgentCore
import BridgeHost
import ClientCore
import CouliNetwork
import Foundation
import Generated
import Router

// Tab 重建时沿用同一个控制器和进行中的流。归属、环境或同意版本变化时先销毁旧对话。
@MainActor
final class AppAgentSession: ObservableObject {
    private weak var router: Router?
    private weak var tracker: AppTracker?
    private weak var config: AppConfig?
    private var controller: AgentChatController?
    private var owner: RequestOwnership?
    private var lastEntry: UUID?
    /// 隐私中心【撤回 AI 服务同意】；撤回成功时同一身份的对话同步清空。
    private(set) lazy var withdrawal = AgentConsentWithdrawal { [weak self] in self?.consentWithdrawn($0) }

    init(router: Router? = nil, tracker: AppTracker? = nil, config: AppConfig? = nil) {
        self.router = router
        self.tracker = tracker
        self.config = config
    }

    static func context(_ entry: RouteDestination) -> AgentContext? {
        guard !entry.readonly, case let .object(values) = entry.params["context"], values.count == 1,
              let (key, value) = values.first, case let .string(text) = value,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.unicodeScalars.count <= 500 else { return nil }
        switch key {
        case "product_key": return .product(text)
        case "order_id": return .order(text)
        default: return nil
        }
    }

    var isActive: Bool {
        controller != nil
    }

    func invalidate() {
        controller?.invalidate()
        controller = nil
        owner = nil
        // 保留已消费的入口 id，账号切换时不能把上一账号的订单再带进来。
    }

    /// 撤回发起时的身份仍是这段对话的主人才清，免得误清刚登录的另一个账号。
    func consentWithdrawn(_ owner: RequestOwnership) {
        guard self.owner == owner else { return }
        controller?.consentWithdrawn()
    }

    func discardIfChanged(_ current: RequestOwnership, availability: AgentAvailability) {
        guard let controller else { return }
        if owner != current || controller.availability.available != availability.available ||
            controller.availability.consentVersion != availability.consentVersion {
            invalidate()
        } else if controller.availability != availability {
            controller.updatePresentation(availability)
        }
    }

    func resolve(
        client: ApiClient, owner: RequestOwnership, availability: AgentAvailability, entry: RouteDestination
    ) -> AgentChatController {
        discardIfChanged(owner, availability: availability)
        let context = lastEntry != entry.id && availability.available ? Self.context(entry) : nil
        lastEntry = entry.id
        if let controller {
            if let context {
                controller.setEntryContext(context)
            }
            return controller
        }
        let chat = AgentChatController(client: client, owner: owner, availability: availability, context: context)
        chat.onBlockedGuide = { [weak router, weak tracker, weak client] route in
            guard tracker?.canRecord(owner, client: client) != false else { return }
            router?.reportBlockedGuide(route)
        }
        chat.onStreamDiagnostic = { [weak tracker, weak config, weak client] diagnostic in
            guard let tracker, tracker.canRecord(owner, client: client) else { return }
            let version = EventDiagnostics.configVersion(configJson: config?.store.snapshotJson ?? "{}")
            tracker.track(
                Self.event(diagnostic, configVersion: version),
                attribution: TrackAttribution(userId: owner.account)
            )
        }
        self.owner = owner
        controller = chat
        return chat
    }
}

extension AppAgentSession {
    /// 原生对话页不使用 H5，也不针对某张卡。所有字段经契约生成函数构造。
    static func event(_ diagnostic: AgentStreamDiagnostic, configVersion: String) -> TrackEvent {
        let page = "AgentChat"
        let bridge = String(BridgeProtocol.contractVersion)
        let unknown = EventDiagnostics.unknown
        let run = diagnostic.runID
        let message = diagnostic.messageID
        switch diagnostic.issue {
        case let .sequenceGap(expected, received):
            return TrackerEvents.agentStreamSeqGap(
                page: page, runId: run, messageId: message, schemaVersion: unknown,
                bridgeVersion: bridge, configVersion: configVersion, h5Release: unknown,
                expected: expected, received: received
            )
        case .frameTooLarge:
            return TrackerEvents.agentStreamFrameTooLarge(
                page: page, runId: run, messageId: message, schemaVersion: unknown,
                bridgeVersion: bridge, configVersion: configVersion, h5Release: unknown
            )
        case let .limit(reason):
            let kind: TrackerEvents.AgentStreamLimit.KindValue = switch reason {
            case .cards: .cards
            case .text: .text
            case .frames: .frames
            }
            return TrackerEvents.agentStreamLimit(
                page: page, runId: run, messageId: message, schemaVersion: unknown,
                bridgeVersion: bridge, configVersion: configVersion, h5Release: unknown, kind: kind
            )
        case let .unknownEvent(type):
            return TrackerEvents.agentStreamUnknownEvent(
                page: page, runId: run, messageId: message, schemaVersion: unknown,
                bridgeVersion: bridge, configVersion: configVersion, h5Release: unknown, type: type
            )
        }
    }
}
