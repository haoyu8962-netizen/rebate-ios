import Foundation
@testable import Network
import XCTest

/// 最终准入只有一个答案：准入闭包放行，传输层就启动，不再因为闭包之后才到的取消否决它。登录据此判断请求「从没发出」
/// （BR-INV-04 待绑定码放回）；两处各看一次取消状态时，恰好在中间取消会把没发出的请求记成已写出。
final class TransportCancelAdmissionTests: XCTestCase {
    private final class Probe: HttpTransportProbe, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [Bool] = []

        var admissions: [Bool] {
            lock.withLock { answers }
        }

        func admitted(_ live: Bool) {
            lock.withLock { answers.append(live) }
        }

        func starting(_: Bool) {}
        func closeRequested() {}
        func invalidated() {}
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = 0

        var value: Int {
            lock.withLock { stored }
        }

        func add() {
            lock.withLock { stored += 1 }
        }
    }

    private func makeRequest() throws -> PreparedRequest {
        let url = try XCTUnwrap(URL(string: "https://api.test.invalid/v1/auth/login/sms"))
        return PreparedRequest(method: "POST", url: url, headers: [:], body: nil)
    }

    private func makeTransport() -> (HttpTransport, Probe) {
        StubURLProtocol.install { _ in .hold("request") }
        let transport = HttpTransport(configuration: StubURLProtocol.configuration())
        let probe = Probe()
        transport.installProbe(probe)
        return (transport, probe)
    }

    /// 闭包执行期间任务被取消，闭包答「可以发」：照它启动（随后被取消，结果未知），两边记录一致。
    func testCancelDuringAdmissionFollowsTheClosure() async throws {
        let (transport, probe) = makeTransport()
        let request = try makeRequest()
        let canceller = CancelFromOutside()
        let sending = Task.detached {
            await transport.send(request, timeoutMillis: 5000, cancelWithTask: true) {
                canceller.cancelAndWait()
                return true
            }
        }
        canceller.arm { sending.cancel() }
        let outcome = await sending.value
        XCTAssertTrue(canceller.seen, "取消确实落在准入闭包里")
        XCTAssertEqual(probe.admissions, [true], "闭包放行后不再否决")
        guard case let .failure(kind) = outcome else { return XCTFail("应当以取消结束") }
        XCTAssertEqual(kind, HttpTransport.kindCancelled)
    }

    /// 同一个瞬间经过 ApiClient：传输层启动了，`sendOnce` 就按已写出结束并通知一次，不能自己再看一次取消状态。
    func testCancelDuringAdmissionIsReportedAsWritten() async throws {
        StubURLProtocol.install { _ in .hold("request") }
        let client = makeHarness().client
        let probe = Probe()
        client.transport.installProbe(probe)
        let ready = try ApiClient.Ready(
            request: makeRequest(), idempotencyKey: nil, accessToken: nil, account: nil,
            generation: client.currentGeneration, sessionWithoutAccess: false
        )
        let canceller = CancelFromOutside()
        let notified = Counter()
        var options = ApiClient.RunOptions(epoch: client.currentEpoch)
        options.callValid = { true }
        options.sendAllowed = {
            canceller.cancelAndWait()
            return true
        }
        options.onWritten = { notified.add() }
        let sending = Task.detached { [options] in
            await client.sendOnce(ready, timeoutMillis: 5000, options)
        }
        canceller.arm { sending.cancel() }
        guard case .written = await sending.value else { return XCTFail("应当按已写出结束") }
        XCTAssertTrue(canceller.seen, "取消确实落在准入闭包里")
        XCTAssertEqual(probe.admissions, [true])
        XCTAssertEqual(notified.value, 1)
    }

    /// 轮到准入时任务已经取消：不问闭包、不启动，调用方不会记成已写出。
    func testAlreadyCancelledNeverAsksTheClosure() async throws {
        let (transport, probe) = makeTransport()
        let asked = Counter()
        let request = try makeRequest()
        let sending = Task.detached {
            while !Task.isCancelled {
                await Task.yield()
            }
            return await transport.send(request, timeoutMillis: 5000, cancelWithTask: true) {
                asked.add()
                return true
            }
        }
        sending.cancel()
        guard case let .failure(kind) = await sending.value else { return XCTFail("应当以取消结束") }
        XCTAssertEqual(kind, HttpTransport.kindCancelled)
        XCTAssertEqual(asked.value, 0)
        XCTAssertEqual(probe.admissions, [false])
    }
}

/// 在准入闭包里从别的线程取消发送任务，等到取消状态生效再返回：取消状态先变，取消处理器随后等传输锁（此刻由闭包的调用者持有）。
private final class CancelFromOutside: @unchecked Sendable {
    private let armed = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?
    private var observed = false

    /// 闭包返回之前任务确实已经取消。
    var seen: Bool {
        lock.withLock { observed }
    }

    func arm(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { self.action = action }
        armed.signal()
    }

    func cancelAndWait() {
        DispatchQueue.global().async { [self] in
            armed.wait()
            lock.withLock { action }?()
        }
        let deadline = Date().addingTimeInterval(5)
        while !Task.isCancelled, Date() < deadline {
            usleep(1000)
        }
        let cancelled = Task.isCancelled
        lock.withLock { observed = cancelled }
    }
}
