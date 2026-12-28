import Foundation

@MainActor
protocol PasteSessionClock: AnyObject {
    var now: ContinuousClock.Instant { get }
    func schedule(until end: ContinuousClock.Instant, _ action: @escaping @MainActor () -> Void)
        -> @MainActor () -> Void
    func expirationDate(for lifetime: Duration) -> Date
}

/// 应用内以连续时钟判定截止。系统的样例过期时间只接受日期，单独换算。
@MainActor
final class SystemPasteSessionClock: PasteSessionClock {
    var now: ContinuousClock.Instant {
        .now
    }

    func expirationDate(for lifetime: Duration) -> Date {
        let seconds = TimeInterval(lifetime.components.seconds)
            + TimeInterval(lifetime.components.attoseconds) / 1e18
        return Date().addingTimeInterval(seconds)
    }

    func schedule(until end: ContinuousClock.Instant,
                  _ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let task = Task {
            try? await Task.sleep(until: end, clock: .continuous)
            guard !Task.isCancelled else { return }
            action()
        }
        return { task.cancel() }
    }
}
