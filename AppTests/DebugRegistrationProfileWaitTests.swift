#if DEBUG
import Combine
@testable import Couli
import Foundation
import Login
import MeCore
import Router
import XCTest

/// 新号登录后等账号资料的调试参数：默认 5 秒，只在本机假登录服务下能调长到 120 秒。
/// 参数名和期望值都写字面量，不取实现里的常量。
@MainActor
final class DebugRegistrationProfileWaitTests: MeTestCase {
    private let fake = "-CouliFakeLoginServer"
    private let flag = "-CouliUITestRegistrationProfileWaitSec"

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
    }

    override func tearDown() {
        UserDefaultsPendingBackend().delete()
        super.tearDown()
    }

    private func wait(_ arguments: [String]) -> UInt64 {
        DebugRegistrationProfileWait.nanoseconds(arguments: arguments)
    }

    func testDefaultsToFiveSecondsWithoutArgument() {
        for arguments in [[], ["Couli"], [fake], ["Couli", fake, "-CouliFakeMe", "me=backfill"]] {
            XCTAssertEqual(wait(arguments), 5_000_000_000, "没给参数应是 5 秒：\(arguments)")
        }
    }

    func testAcceptsWholeSecondsFromFiveToOneHundredTwenty() {
        let expected: [(String, UInt64)] = [
            ("5", 5_000_000_000), ("6", 6_000_000_000), ("60", 60_000_000_000),
            ("119", 119_000_000_000), ("120", 120_000_000_000),
        ]
        for (value, nanoseconds) in expected {
            XCTAssertEqual(wait([fake, flag, value]), nanoseconds, "取值 \(value)")
            XCTAssertEqual(wait(["Couli", flag, value, fake]), nanoseconds, "参数先后不影响结果，取值 \(value)")
        }
    }

    func testIgnoredWithoutFakeLoginServer() {
        for arguments in [[flag, "60"], [flag, "120"], ["Couli", "-CouliFakeMe", "me=backfill", flag, "60"]] {
            XCTAssertEqual(wait(arguments), 5_000_000_000, "没启用假登录服务应是 5 秒：\(arguments)")
        }
    }

    func testOutOfRangeFallsBackToFiveSeconds() {
        // 最后两个是 UInt64 的最大值和再加 1：不能因乘法或转换溢出而崩溃。
        for value in ["0", "1", "4", "121", "600", "18446744073709551615", "18446744073709551616"] {
            XCTAssertEqual(wait([fake, flag, value]), 5_000_000_000, "超出范围应是 5 秒：\(value)")
        }
    }

    func testMalformedValueFallsBackToFiveSeconds() {
        for value in ["-1", "-60", "60.0", "60.5", "abc", "60s", "0x3C", "", " 60"] {
            XCTAssertEqual(wait([fake, flag, value]), 5_000_000_000, "不是整数秒应是 5 秒：「\(value)」")
        }
    }

    func testMissingValueFallsBackToFiveSeconds() {
        XCTAssertEqual(wait([fake, flag]), 5_000_000_000, "参数在末尾、没有取值")
        XCTAssertEqual(wait([flag, fake]), 5_000_000_000, "后面跟的是另一个参数")
        XCTAssertEqual(wait([fake, flag, "-CouliHideDebugInfo", "60"]), 5_000_000_000, "不能跳过别的参数去找数字")
    }

    func testRepeatedArgumentFallsBackToFiveSeconds() {
        for arguments in [[flag, "60", flag, "90"], [flag, "60", flag, "60"], [flag, "60", flag], [flag, flag, "60"]] {
            XCTAssertEqual(wait([fake] + arguments), 5_000_000_000, "重复出现应是 5 秒：\(arguments)")
        }
    }

    /// 单测只跑调试包，正式包的分支执行不到，这里核对源码：开关只在 #if DEBUG 里，正式包分支写死 5 秒。
    func testReleaseBranchIsFixedAtFiveSeconds() throws {
        let caller = "App/Sources/Me/AppMe+RegistrationInvite.swift"
        var found: Set<String> = []
        for path in try SourceScan.productFiles() where path.hasSuffix(".swift") {
            let text = try SourceScan.code(SourceScan.read(path))
            guard text.contains("RegistrationProfileWait") else { continue }
            for line in SourceScan.lines(text)
                where line.text.contains("DebugRegistrationProfileWait") || line.text.contains(flag) {
                found.insert(path)
                XCTAssertTrue(line.debug, "\(path):\(line.number) 的开关不在 #if DEBUG 里")
            }
        }
        XCTAssertEqual(found, [caller, "App/Sources/Debug/DebugRegistrationProfileWait.swift"])
        let release = try SourceScan.lines(SourceScan.code(SourceScan.read(caller))).filter { !$0.debug }
        XCTAssertEqual(release.filter { $0.text.contains("return 5_000_000_000") }.count, 1, "正式包应固定等 5 秒")
    }

    /// RegistrationInviteTests 的超时用例只限制最晚 9 秒放行，没有限制最早；这里补上「不到 5 秒不放行」。
    /// 不看有没有回到 OrderList：那要靠 UserDefaults.standard 里的待办，宿主应用启动时也会读它，可能先把它消费掉。
    /// 所以直接开登录页、不登记待办，只认本用例这个 Router 发出的放行通知。从没进入暂缓就不会有通知，会等到超时失败。
    func testLoginWithoutArgumentWaitsFiveSecondsBeforeSkipping() async {
        XCTAssertFalse(ProcessInfo.processInfo.arguments.contains(flag), "跑这条用例时不能带调长参数")
        script.on("GET /v1/me", .hold)
        script.on("POST /v1/auth/login/sms", .envelope(code: 0, data: #"{"user_id":"user-a","is_new_user":true,"#
                + #""tokens":{"access_token":"a","refresh_token":"b","session_scope":"full"}}"#, headers: [:]))
        let fixture = make(account: nil)
        fixture.router.open(RouteRequest(route: "Login", from: .inApp))
        var released: [ContinuousClock.Instant] = []
        let watch = fixture.router.pendingHoldReleased.sink { _ in released.append(ContinuousClock.now) }
        defer { watch.cancel() }
        // 从登录前开始计时，到放行通知发出为止：机器慢只会让量到的时间变长，时长下限不会因此误报。
        let start = ContinuousClock.now
        let outcome = await fixture.login.service.login(
            phone: "13800138000", code: "123456", consentAtMillis: 100, invite: "", restricted: false
        )
        XCTAssertEqual(outcome.stateRaw, LoginOutcome.loggedIn)
        await waitUntil("资料一直不回也要放行", timeout: 30) { !released.isEmpty }
        guard let first = released.first else { return }
        XCTAssertGreaterThanOrEqual(start.duration(to: first), .milliseconds(4900), "不到 5 秒就跳过了填写邀请码")
        XCTAssertFalse(requests("GET", "/v1/me").isEmpty, "放行前应查过账号资料")
        XCTAssertFalse(fixture.router.pendingHeld)
        XCTAssertNil(fixture.me.registrationInvite)
    }
}
#endif
