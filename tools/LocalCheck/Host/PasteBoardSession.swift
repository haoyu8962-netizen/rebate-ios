import UIKit

/// iOS 26.5 模拟器反复检测新样例会耗尽系统服务的文件描述符。
/// 仅该运行时在连续测量期间保留一组不变的内置输入，不保留检测结果。
@MainActor
final class PasteBoardSession {
    static let reuseOnSimulator: Bool = {
        #if targetEnvironment(simulator)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return version.majorVersion == 26 && version.minorVersion == 5
        #else
        return false
        #endif
    }()

    static let shared = PasteBoardSession(reuse: reuseOnSimulator, idle: .seconds(15), lifetime: .seconds(60))

    private let reuse: Bool
    private let idle: Duration
    private let lifetime: Duration
    private let clock: any PasteSessionClock
    private var cancelTimer: (@MainActor () -> Void)?
    private var timerNumber = 0
    private var current: UIPasteboard?
    private var version = 0
    private var leased = false
    private var expiry = ContinuousClock.now
    private var deadline = ContinuousClock.now

    init(reuse: Bool, idle: Duration, lifetime: Duration, clock: any PasteSessionClock = SystemPasteSessionClock()) {
        self.reuse = reuse
        self.idle = idle
        self.lifetime = lifetime
        self.clock = clock
    }

    var active: Bool {
        current != nil
    }

    func acquire() -> UIPasteboard {
        if reuse, !leased, let current, isCurrent(current) {
            leased = true
            schedule(until: expiry)
            return current
        }
        stop()
        let board = UIPasteboard.withUniqueName()
        expiry = clock.now + lifetime
        board.setObjects(
            PasteSample.all.map { $0.text as NSString }, localOnly: true,
            expirationDate: clock.expirationDate(for: lifetime)
        )
        current = board
        version = board.changeCount
        leased = true
        schedule(until: expiry)
        return board
    }

    func isCurrent(_ board: UIPasteboard) -> Bool {
        current === board && deadline > clock.now && board.changeCount == version
            && board.numberOfItems == PasteSample.all.count
    }

    func release(_ board: UIPasteboard, cancelled: Bool) {
        guard current === board, leased else { return }
        guard reuse, !cancelled, isCurrent(board) else {
            stop()
            return
        }
        leased = false
        schedule(until: min(expiry, clock.now + idle))
    }

    func stop() {
        cancelSchedule()
        leased = false
        guard let current else { return }
        self.current = nil
        UIPasteboard.remove(withName: current.name)
    }

    private func cancelSchedule() {
        timerNumber &+= 1
        cancelTimer?()
        cancelTimer = nil
    }

    private func schedule(until end: ContinuousClock.Instant) {
        cancelSchedule()
        deadline = end
        let number = timerNumber
        cancelTimer = clock.schedule(until: end) { [weak self] in
            // 已入队的旧计时通知即使在重新测量后抵达，也只能结束它自己那轮等待。
            guard let self, timerNumber == number else { return }
            stop()
        }
    }
}
