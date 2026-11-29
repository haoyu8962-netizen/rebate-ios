import AuthenticationServices
@testable import Couli
import Foundation
import XCTest

/// 系统授权会话截获夹具（AuthSystemSessionProbe）的自检（D10-4000）：替换有效、还原后 start / cancel 恢复原值，失败路径也还原。
/// 断言失败路径另由 AuthSessionResetRouteTests.tearDown 逐例核对（底座上的红用例就是这条路径）。
@MainActor
final class AuthSystemSessionProbeTests: XCTestCase {
    private struct Fault: Error {}

    override func tearDown() {
        XCTAssertEqual(AuthSystemSessionProbe.current(), AuthSystemSessionProbe.original, "start / cancel 已还原")
    }

    /// 两个方法都被替换、还原后都恢复原值；重复还原无害，可以再装一轮。
    func testUninstallRestoresBothImplementations() throws {
        let before = AuthSystemSessionProbe.current()
        for round in 1...2 {
            let probe = AuthSystemSessionProbe()
            defer { probe.uninstall() }
            try probe.install()
            XCTAssertNotEqual(AuthSystemSessionProbe.current().start, before.start, "第 \(round) 轮：start 已替换")
            XCTAssertNotEqual(AuthSystemSessionProbe.current().cancel, before.cancel, "第 \(round) 轮：cancel 已替换")
            probe.uninstall()
            XCTAssertEqual(AuthSystemSessionProbe.current(), before, "第 \(round) 轮：恢复原值")
            probe.uninstall()
            XCTAssertEqual(AuthSystemSessionProbe.current(), before)
        }
    }

    /// 用例自己不还原：登记的 teardown block 还原（XCTest 对抛错、断言失败、setUp 失败的用例同样执行它）。
    func testTeardownBlockRestoresWithoutExplicitUninstall() throws {
        let before = AuthSystemSessionProbe.current()
        // 先登记的后执行：在夹具的还原之后核对
        addTeardownBlock { @MainActor in
            XCTAssertEqual(AuthSystemSessionProbe.current(), before, "teardown block 已还原")
        }
        _ = try AuthSystemSessionProbe.installed(for: self)
        XCTAssertNotEqual(AuthSystemSessionProbe.current(), before, "前提：替换着")
    }

    /// 收尾先收现场、再还原：收现场时与它之后收敛期间仍在截获，收完才恢复原值。
    func testSettleRunsHooksWhileStillReplaced() async throws {
        let before = AuthSystemSessionProbe.current()
        let probe = try AuthSystemSessionProbe.installed(for: self)
        let url = try XCTUnwrap(URL(string: "https://oauth.taobao.com/authorize"))
        let trace = AuthResetTrace()
        probe.beforeRestore {
            trace.entries.append(AuthSystemSessionProbe.current() == before ? "restored" : "replaced")
            Task { @MainActor in
                trace.entries.append(AuthSystemSessionProbe.current() == before ? "late:restored" : "late:replaced")
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "couli") { @Sendable _, _ in }
                XCTAssertTrue(session.start(), "收敛期间的 start 仍被截获")
            }
        }
        await probe.settleAndUninstall()
        XCTAssertEqual(trace.entries, ["replaced", "late:replaced"])
        XCTAssertEqual(AuthSystemSessionProbe.current(), before, "收完已恢复原值")
    }

    /// 只换了一半就失败（setUp 中途失败）：照样还原。
    func testPartialInstallIsRestored() {
        let before = AuthSystemSessionProbe.current()
        let probe = AuthSystemSessionProbe()
        addTeardownBlock { probe.uninstall() }
        XCTAssertThrowsError(try probe.install { throw Fault() })
        XCTAssertNotEqual(AuthSystemSessionProbe.current().start, before.start, "前提：start 已替换")
        XCTAssertEqual(AuthSystemSessionProbe.current().cancel, before.cancel, "前提：cancel 还没替换")
        probe.uninstall()
        XCTAssertEqual(AuthSystemSessionProbe.current(), before, "恢复原值")
    }

    /// 上一个没还原就再装：报错，并已恢复原值（不会把替换实现当成原值记下来）。
    func testInstallOverLeftoverRestoresAndThrows() throws {
        let before = AuthSystemSessionProbe.current()
        let first = AuthSystemSessionProbe()
        addTeardownBlock { first.uninstall() }
        try first.install()
        let second = AuthSystemSessionProbe()
        addTeardownBlock { second.uninstall() }
        XCTAssertThrowsError(try second.install())
        XCTAssertEqual(AuthSystemSessionProbe.current(), before, "恢复原值")
    }

    /// 截获有效：start / cancel 走到夹具（没设展示锚点，万一没截获，系统 start 也只会返回 false，不弹页）。
    func testProbeCapturesStartAndCancel() throws {
        let probe = try AuthSystemSessionProbe.installed(for: self)
        let url = try XCTUnwrap(URL(string: "https://oauth.taobao.com/authorize"))
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "couli") { @Sendable _, _ in }
        XCTAssertTrue(session.start(), "start 走到替换实现")
        XCTAssertEqual(probe.starts, 1)
        XCTAssertEqual(probe.cancels(), 0)
        session.cancel()
        XCTAssertEqual(probe.cancels(), 1, "cancel 走到替换实现")
    }
}
