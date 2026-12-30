import AuthenticationServices
@testable import Couli
import Foundation
import SwiftUI
import XCTest

/// 从商品分享去授权的两处收尾：
/// 服务端以 30104 退回凭证后重新授权，途中停下时没有凭证在途，下次点击要直接重新发起；
/// 凭证已提交但没拿到结果时，在后台到达的断线或服务端错误也要说明一次，同时仍保留回查资格。
@MainActor
final class ShareRecoveryOutcomeGuardTests: MeTestCase {
    private typealias Stub = AuthConfirmationStub
    private typealias Network = WalletStubProtocol

    private static let lostKey = "buy.timeout"

    // MARK: - 30104 后重新授权，途中停下

    func testClosingSecondLoginStartsOverOnNextClick() async throws {
        let flow = try await startTaobaoShare()
        let login = try await openSecondLogin(flow)
        login.completion(nil, ASWebAuthenticationSessionError(.canceledLogin))
        await flow.waitReturn()
        XCTAssertNil(flow.page.toast, "用户自己取消，不提示")
        try await expectStartsOver(flow, urls: 2, starts: 2)
    }

    func testLostAddressDuringRecoveryStartsOverOnNextClick() async throws {
        let flow = try await startTaobaoShare()
        let url = try await loseFirstAddress(flow)
        Network.release(url, with: .lost)
        await flow.waitReturn()
        try flow.expectWarning(Self.lostKey)
        try flow.expectToastIsNotRepeated()
        try await expectStartsOver(flow, urls: 3, starts: 1)
    }

    func testLostAddressInBackgroundDuringRecoveryStartsOverOnNextClick() async throws {
        let flow = try await startTaobaoShare()
        let url = try await loseFirstAddress(flow)
        try await flow.receiveRefusal(url, .lost, .inBackground)
        try await flow.leave(.cancel)
        try flow.expectWarning(Self.lostKey)
        try await expectStartsOver(flow, urls: 3, starts: 1)
    }

    func testSystemBackDuringRecoveryStartsOverOnNextClick() async throws {
        let flow = try await startTaobaoShare()
        _ = try await flow.holdRecoveryURL()
        try await flow.leave(.systemBack)
        XCTAssertNil(flow.page.toast)
        try await expectStartsOver(flow, urls: 2, starts: 1)
    }

    /// 第二份凭证已经提交，结果又未明：这时必须先回查，不能重新发起。
    func testLostSecondBindingStillRequiresRead() async throws {
        let flow = try await startTaobaoShare()
        let login = try await openSecondLogin(flow)
        login.completion(AuthResetStub.callback, nil)
        let bind = try await Stub.held(Stub.bind, number: 2)
        Network.release(bind, with: .lost)
        await flow.waitReturn()
        try flow.expectWarning(Self.lostKey)
        XCTAssertEqual(flow.action?.needsVerification, true)
        try await flow.expectGenerated(reading: flow.clickAndRead())
        flow.expectTaobaoAttempts(urls: 2, starts: 2, binds: 2)
    }

    private func openSecondLogin(_ flow: ShareSystemBackFlow) async throws -> WebCodeFakeLauncher.Start {
        let url = try await flow.holdRecoveryURL()
        Stub.releaseURL(url, number: 1)
        await authResetWait { flow.web.launcher.starts.count == 2 }
        XCTAssertEqual(flow.web.launcher.starts.count, 2, "前提是重新打开了登录")
        return try XCTUnwrap(flow.web.launcher.starts.last)
    }

    /// 读取断线后网络层自动重试一次，返回这次重试；它也断线才算没取到地址。
    private func loseFirstAddress(_ flow: ShareSystemBackFlow) async throws -> Int {
        let first = try await flow.holdRecoveryURL()
        Network.release(first, with: .lost)
        return try await Stub.held(Stub.url, number: 3)
    }

    /// `urls`、`starts`：到此刻为止取地址和打开登录的次数。
    private func expectStartsOver(_ flow: ShareSystemBackFlow, urls: Int, starts: Int) async throws {
        XCTAssertEqual(flow.action?.needsVerification, false, "上一份凭证已被退回，没有结果可查")
        await flow.expectNothingGenerated()
        let list = try await flow.clickAndRead()
        Network.release(list, with: Stub.rows("unbound"))
        _ = try await Stub.held(Stub.url, number: urls + 1)
        flow.expectTaobaoAttempts(urls: urls + 1, starts: starts)
    }

    // MARK: - 结果未明的失败在后台到达

    func testLostResponseInBackgroundIsExplainedOnce() async throws {
        let flow = try await unknownInBackground(.lost)
        try await flow.leave(.cancel)
        try flow.expectWarning(Self.lostKey)
        try flow.expectToastIsNotRepeated()
        XCTAssertEqual(flow.action?.needsVerification, true)
        try await flow.expectGenerated(reading: flow.clickAndRead())
        flow.expectTaobaoAttempts()
    }

    func testServerErrorInBackgroundIsExplainedAfterSystemBack() async throws {
        let flow = try await unknownInBackground(.broken)
        try await flow.leave(.systemBack)
        let toast = try XCTUnwrap(flow.page.toast, "回到原分享页必须说明原因")
        XCTAssertTrue(toast.text.contains("6789ab"), toast.text)
        XCTAssertFalse(toast.text.contains("{"), toast.text)
        XCTAssertEqual(toast.icon, .warning)
        try flow.expectToastIsNotRepeated()
        XCTAssertEqual(flow.action?.needsVerification, true)
    }

    /// 凭证已经提交过，进度页不能还叫用户去授权。
    func testProgressPageExplainsLostResponse() async throws {
        try A11yTree.enable(self)
        let flow = try await unknownInBackground(.lost)
        let page = try ShareAuthorizationProgress(config: XCTUnwrap(flow.manage),
                                                  authorization: XCTUnwrap(flow.action))
        let canvas = A11yCanvas(AnyView(page))
        defer { canvas.close() }
        await canvas.pump(0.3)
        let labels = A11yTree.nodes(canvas.root).map(\.label)
        let texts = AppShareTexts()
        XCTAssertTrue(labels.contains { $0.contains(texts.text(Self.lostKey)) }, "\(labels)")
        XCTAssertFalse(labels.contains { $0.contains(texts.text("error.30101")) }, "\(labels)")
    }

    private func unknownInBackground(_ reply: Network.Reply) async throws -> ShareSystemBackFlow {
        let flow = try await startTaobaoShare()
        let bind = try await flow.holdBinding()
        try await flow.receiveRefusal(bind, reply, .inBackground)
        return flow
    }
}
