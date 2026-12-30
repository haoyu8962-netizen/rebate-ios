/// `ConfigStore.observe` 的令牌：释放或 `cancel()` 时注销。
public final class ConfigObservation {
    private var cancelAction: (() -> Void)?

    init(_ cancel: @escaping () -> Void) {
        cancelAction = cancel
    }

    public func cancel() {
        cancelAction?()
        cancelAction = nil
    }

    deinit {
        cancelAction?()
    }
}
