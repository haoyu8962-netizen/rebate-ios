import Foundation
import Network

/// 网络恢复监听（BR-ID-11：设备注册提前补一次）。可注入，单测用假监听。只在主线程使用。
public protocol NetworkRecoveryMonitoring: AnyObject {
    /// 开始监听；已在监听时不重复。之后网络每次从不可用变为可用，在主线程调一次 `onRecovered`。
    func start(onRecovered: @escaping () -> Void)
    /// 停止监听（撤回同意）；停止后不再回调，可以再次开始。
    func stop()
}

/// 生产实现：NWPathMonitor，回调在主队列。只看有没有可用网络，不读取网络名称、地址等信息；iOS 不需要声明权限（03 §4.9）。
public final class NetworkRecoveryMonitor: NetworkRecoveryMonitoring {
    private var running: (monitor: NWPathMonitor, transition: NetworkRecoveryTransition)?

    public init() {}

    deinit {
        running?.monitor.cancel()
    }

    public func start(onRecovered: @escaping () -> Void) {
        guard running == nil else { return }
        // NWPathMonitor 取消后不能再启动，每次开始都新建。
        let monitor = NWPathMonitor()
        let transition = NetworkRecoveryTransition(onRecovered: onRecovered)
        monitor.pathUpdateHandler = { path in
            transition.update(available: path.status == .satisfied)
        }
        running = (monitor, transition)
        monitor.start(queue: .main)
    }

    public func stop() {
        running?.transition.cancel()
        running?.monitor.cancel()
        running = nil
    }
}

/// 一次监听里「不可用 → 可用」的判断。首次回调只记下当时的状态：已联网时的首次回调不算恢复。
/// 只在主线程创建与使用（跨 pathUpdateHandler 的 @Sendable 边界）。
final class NetworkRecoveryTransition: @unchecked Sendable {
    private var available: Bool?
    private var onRecovered: (() -> Void)?

    init(onRecovered: @escaping () -> Void) {
        self.onRecovered = onRecovered
    }

    func update(available now: Bool) {
        let recovered = available == false && now
        available = now
        if recovered {
            onRecovered?()
        }
    }

    /// 停止监听：已经排在主队列里的回调也不再通知。
    func cancel() {
        onRecovered = nil
    }
}
