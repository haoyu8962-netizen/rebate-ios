import BridgeHost
import Generated

public enum ExternalProductOutcome: Sendable {
    case opened, unresolved, abandoned
}

extension ExternalWebController {
    func cancelProduct() {
        productTask?.cancel()
        productTask = nil
    }

    /// BR-ATTR-29：先立即取消 WebKit 的原导航。同一时间只识别一次，结果回来后才报告实际去向。
    func productReflow(
        url: String, decision: ExternalNavDecision, frame: TrackerEvents.ExternalPageNavHost.FrameValue
    ) {
        guard !tornDown else { return }
        guard deps.consented(), deps.productIntercept(), let match = decision.match else {
            notice = .blocked
            reportUnionHit(decision.match, frame: frame, outcome: .block)
            return
        }
        guard productTask == nil else {
            reportUnionHit(match, frame: frame, outcome: .block)
            return
        }
        notice = nil
        let request = deps.onProductIntent(ProductIntentURL.withoutFragment(url), match.platform)
        productTask = request
        Task { @MainActor [weak self] in
            let outcome = await request.value
            guard !request.isCancelled, let self, !tornDown else { return }
            productTask = nil
            switch outcome {
            case .opened:
                reportUnionHit(match, frame: frame, outcome: .parseOk)
            case .unresolved:
                notice = .productUnresolved
                reportUnionHit(match, frame: frame, outcome: .parseFailed)
            case .abandoned:
                break
            }
        }
    }
}
