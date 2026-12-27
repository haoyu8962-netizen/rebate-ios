@testable import Couli
import Login
import MeCore
import XCTest

/// 真实适配器可重复使用。手动控制两次回调的顺序，不弹出平台界面或调用核验接口。
@MainActor
private final class PendingReverifyAdapter: ThirdPartyAuthorizer {
    let provider: String
    let installed: Bool? = true
    let available = true
    private(set) var aborts = 0
    private var callbacks: [String: CheckedContinuation<OAuthAuthorization, Never>] = [:]

    init(provider: String) {
        self.provider = provider
    }

    func authorize(nonce: String) async -> OAuthAuthorization {
        await withCheckedContinuation { callbacks[nonce] = $0 }
    }

    func abort() {
        aborts += 1
    }

    func wait(_ nonce: String) async throws {
        for _ in 0..<200 where callbacks[nonce] == nil {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertNotNil(callbacks[nonce])
    }

    func finish(_ nonce: String) {
        callbacks.removeValue(forKey: nonce)?.resume(returning: .failed)
    }

    func endAll() {
        for callback in callbacks.values {
            callback.resume(returning: .cancelled)
        }
        callbacks.removeAll()
    }
}

@MainActor
final class ReverifyAuthorizationOwnershipTests: XCTestCase {
    private func reorderedCompletions(_ provider: Reverification.Provider, cancelTask: Bool) async throws {
        let adapter = PendingReverifyAdapter(provider: provider.rawValue)
        defer { adapter.endAll() }
        let host = AppReverifyAuthorization(adapters: [provider.rawValue: adapter])
        let first = Task { @MainActor in await host.authorize(provider, nonce: "previous") }
        try await adapter.wait("previous")
        if cancelTask {
            first.cancel()
        }
        host.cancel()
        let current = Task { @MainActor in await host.authorize(provider, nonce: "current") }
        try await adapter.wait("current")
        adapter.finish("previous")
        if case .cancelled = await first.value {} else {
            XCTFail("旧回调只能返回取消")
        }
        adapter.finish("current")
        if case .failed = await current.value {} else {
            XCTFail("新一轮未收到自己的结果")
        }
        XCTAssertEqual(adapter.aborts, 1)
    }

    func testAppleRetryAfterCancelledTaskKeepsItsOwnCallback() async throws {
        try await reorderedCompletions(.apple, cancelTask: true)
    }

    func testWeChatRetryWithoutTaskCancellationCannotPickUpTheFirstResult() async throws {
        try await reorderedCompletions(.wechat, cancelTask: false)
    }

    func testLateCompletionDoesNotLoseAbilityToCancelCurrentRequest() async throws {
        let adapter = PendingReverifyAdapter(provider: OAuthProvider.apple)
        defer { adapter.endAll() }
        let host = AppReverifyAuthorization(adapters: [adapter.provider: adapter])
        let first = Task { @MainActor in await host.authorize(.apple, nonce: "previous") }
        try await adapter.wait("previous")
        first.cancel()
        host.cancel()
        let current = Task { @MainActor in await host.authorize(.apple, nonce: "current") }
        try await adapter.wait("current")
        adapter.finish("previous")
        _ = await first.value
        host.cancel()
        host.cancel()
        XCTAssertEqual(adapter.aborts, 2)
        adapter.finish("current")
        if case .cancelled = await current.value {} else {
            XCTFail("已取消的核验仍处理了平台结果")
        }
    }

    func testWrongProviderRemainsUnavailable() {
        let adapter = PendingReverifyAdapter(provider: OAuthProvider.wechat)
        let host = AppReverifyAuthorization(adapters: [OAuthProvider.apple: adapter])
        XCTAssertFalse(host.available(.apple))
        XCTAssertFalse(host.available(.wechat))
    }
}
