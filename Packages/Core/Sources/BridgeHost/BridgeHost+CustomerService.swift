import Foundation

/// 返回 nil 表示来源已失效。只有实际交给客服入口的 true / false 才回给原文档。
public typealias BridgeCustomerServiceCall = @MainActor (@escaping @MainActor () -> Bool) async -> Bool?

/// 原生从当前容器捕获发起页。prepare 只取身份，真正外跳必须等统一强更与调用归属检查完成。
@MainActor
public protocol CustomerServiceOpening: AnyObject {
    var supportsCustomerService: Bool { get }
    func prepareCustomerService(origin: String, ui: any BridgeUI) -> BridgeCustomerServiceCall?
}

public extension CustomerServiceOpening {
    var supportsCustomerService: Bool {
        true
    }
}

extension BridgeHost {
    func declaresService(_ method: String) -> Bool {
        method != "cs.open" || (services as? CustomerServiceOpening)?.supportsCustomerService == true
    }

    /// entry、context 已按契约校验。客服链接只用原生配置，页面参数不交给客服入口、不带过等待点。
    func prepareParams(_ context: BridgeContext) -> BridgeParams {
        guard context.method == "cs.open" else { return BridgeParams(raw: context.params) }
        let origin = context.origin
        guard let ui, let service = services as? CustomerServiceOpening else {
            return BridgeParams(raw: [:])
        }
        return BridgeParams(
            raw: [:],
            origin: origin,
            customerService: service.prepareCustomerService(origin: origin, ui: ui)
        )
    }

    func dispatchCustomerService(_ args: BridgeParams, owner: BridgeCallOwner) async -> BridgeOutcome {
        guard let origin = args.origin else { return .fail(BridgeCode.notSupported) }
        guard let open = args.customerService else { return .fail(BridgeCode.nativeError) }
        let current = { @MainActor [weak self] in
            guard let self, !Task.isCancelled, owner.validity.isValid, ui != nil,
                  !disabledMethods().contains("cs.open"), acceptsOrigin(origin),
                  caller().update == BridgeUpdateState.supported else { return false }
            return stillOwned(generation: owner.generation, state: owner.state)
        }
        guard current(), let opened = await open(current), current() else {
            return .fail(BridgeCode.nativeError)
        }
        return .ok(["opened": opened])
    }
}
