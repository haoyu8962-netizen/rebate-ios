@testable import Couli
import Foundation
import ObjectiveC
import Purchase
import Router
import SwiftUI
import Trade
import UIKit
import XCTest

/// 拼多多外跳的本机应答。放在主线程隔离之外，应答闭包由网络线程调用。
enum PddReturnStub {
    typealias Stub = AuthConfirmationStub
    static let url = "/v1/unions/pdd/auth-url"

    static func rows(_ status: String) -> WalletStubProtocol.Reply {
        Stub.success(#"{"items":[{"platform":"pdd","status":"\#(status)"}]}"#)
    }

    static var address: WalletStubProtocol.Reply {
        let expiry = ISO8601DateFormatter().string(from: Date().addingTimeInterval(900))
        let plan = #"{"primary":{"type":"universal_link","value":"\#(PddOpenProbe.address)"},"#
            + #""fallbacks":[],"expire_at":"\#(expiry)"}"#
        return Stub.success(#"{"state":"P1","auth_jump":\#(plan)}"#)
    }

    static func install(list: WalletStubProtocol.Reply, url urlReply: WalletStubProtocol.Reply = address) {
        WalletStubProtocol.install { request in
            switch request.path {
            case Stub.list: list
            case url: urlReply
            default: Stub.success("{}")
            }
        }
    }
}

/// 截住 `UIApplication.open`，只记录地址并按 `accepts` 回答，不离开测试进程。其余外跳代码保持真实。
final class PddOpenProbe: @unchecked Sendable {
    typealias Completion = @convention(block) (Bool) -> Void
    typealias Open = @convention(block) (AnyObject, NSURL, NSDictionary, Completion?) -> Void
    static let address = "https://auth.example.invalid/pdd?state=P1"
    private static let selector = NSSelectorFromString("openURL:options:completionHandler:")

    private let lock = NSLock()
    private let accepts: Bool
    private var urls: [String] = []
    private var original: IMP?

    private init(accepts: Bool) {
        self.accepts = accepts
    }

    @MainActor
    static func installed(for test: XCTestCase, accepts: Bool) throws -> PddOpenProbe {
        let probe = PddOpenProbe(accepts: accepts)
        let method = try XCTUnwrap(class_getInstanceMethod(UIApplication.self, selector))
        let replacement: Open = { [weak probe] _, url, _, completion in
            guard let probe else { return }
            probe.lock.withLock { probe.urls.append(url.absoluteString ?? "") }
            completion?(probe.accepts)
        }
        probe.original = method_setImplementation(method, imp_implementationWithBlock(replacement))
        test.addTeardownBlock { @MainActor in
            await authResetDrain()
            probe.uninstall()
        }
        return probe
    }

    var opened: [String] {
        lock.withLock { urls }
    }

    private func uninstall() {
        guard let original, let method = class_getInstanceMethod(UIApplication.self, Self.selector) else { return }
        method_setImplementation(method, original)
        self.original = nil
    }
}
