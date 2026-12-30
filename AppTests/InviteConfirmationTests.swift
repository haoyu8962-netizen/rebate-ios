import ClientCore
import Clipboard
@testable import Couli
import Foundation
import Login
import MeCore
import Router
import XCTest

extension InviteLinkWiringTests {
    private func clipboard(_ fixture: MeAppFixture) -> AppClipboard {
        let file = ClientFile(name: "records.json", baseDirectory: MeAppFixture.localDirectory(suiteName))
        let clipboard = AppClipboard.make(
            network: fixture.network, routing: fixture.routing, privacy: fixture.routing.privacy,
            config: fixture.config, login: fixture.login, system: FakeSystemClipboard(),
            records: ClipboardRecordsCleaner(store: ClipboardFileStore(file: file))
        )
        clipboard.inviteAccount = fixture.me
        fixture.me.clipboard = clipboard
        fixture.login.clipboard = clipboard
        clipboard.sceneActive()
        return clipboard
    }

    func testMemberInvitationBindsOnlyAfterConfirmationAndSendsOnlyExtractedCode() async throws {
        script.ok("POST /v1/me/inviter", "{}")
        let fixture = try await eligibleMember()
        let app = clipboard(fixture)
        let text = "好友邀请信息 邀请码 k7m2qx 快来"
        app.pasted(entry: ManualPasteAction.entryHome, text: text)
        let result = try XCTUnwrap(app.result)
        guard case let .inviteConfirm(code) = result.kind else { return XCTFail("需要邀请确认") }
        XCTAssertEqual(code, "K7M2QX")
        XCTAssertTrue(requests("POST", "/v1/me/inviter").isEmpty)
        app.confirmInvite(result.id)
        app.confirmInvite(result.id)
        await waitUntil("会员绑定未完成") { fixture.me.inviteBound || app.result != nil }
        let sent = requests("POST", "/v1/me/inviter")
        XCTAssertEqual(sent.count, 1)
        let call = try XCTUnwrap(sent.first)
        XCTAssertEqual(call.json as? [String: String], ["invite_code": "K7M2QX"])
        XCTAssertNotNil(call.header("Idempotency-Key"))
        XCTAssertTrue(requests("POST", "/v1/inputs/parse").isEmpty)
        XCTAssertTrue(fixture.me.inviteBound)
        XCTAssertFalse(fixture.me.availableRoutes().contains("InviteBackfill"))
        XCTAssertNil(fixture.login.pendingInvite.peek())
        let digest = try XCTUnwrap(app.fingerprints.digest(text, create: false))
        XCTAssertNotEqual(digest, ClipboardText.sha256(text))
        XCTAssertTrue(app.inviteHistory.recentlyPrompted(digest))
        XCTAssertFalse(app.inviteHistory.stamps().contains { $0.hash.contains("K7M2QX") })
    }

    func testSearchInvitationSendsOnlyTheConfirmedMembersCodeOnce() async throws {
        script.ok("POST /v1/me/inviter", "{}")
        let fixture = try await eligibleMember()
        let app = clipboard(fixture)
        let search = RouteDestination(route: AppClipboard.searchRoute)
        fixture.router.path = [search]
        app.submitSearchText("好友邀请码 K7M2QX 欢迎加入", origin: search.id.uuidString, source: .searchField)
        let prompt = try XCTUnwrap(app.result)
        guard case let .inviteConfirm(code) = prompt.kind else { return XCTFail("只应显示邀请确认") }
        XCTAssertEqual(code, "K7M2QX")
        XCTAssertTrue(requests("POST", "/v1/me/inviter").isEmpty)
        XCTAssertFalse(fixture.me.inviteBound)
        app.confirmInvite(prompt.id)
        app.confirmInvite(prompt.id)
        await waitUntil("搜索邀请确认后没有完成绑定") { fixture.me.inviteBound || app.result != nil }
        XCTAssertTrue(fixture.me.inviteBound)
        XCTAssertEqual(fixture.router.path.last?.id, search.id)
        let sent = requests("POST", "/v1/me/inviter")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.json as? [String: String], ["invite_code": "K7M2QX"])
        XCTAssertTrue(requests("POST", "/v1/inputs/parse").isEmpty)
    }

    func testSearchInvitationDroppedOnAccountChange() async throws {
        let fixture = try await eligibleMember()
        let app = clipboard(fixture)
        let search = RouteDestination(route: AppClipboard.searchRoute)
        fixture.router.path = [search]
        app.submitSearchText("邀请码 K7M2QX", origin: search.id.uuidString, source: .searchField)
        let id = try XCTUnwrap(app.result?.id)
        try fixture.switchAccount(to: "user-b")
        app.confirmInvite(id)
        await settle()
        XCTAssertNil(fixture.login.pendingInvite.peek())
        XCTAssertTrue(requests("POST", "/v1/me/inviter").isEmpty)
        XCTAssertTrue(requests("POST", "/v1/inputs/parse").isEmpty)
    }

    func testIneligibleSelfAndStaleConfirmationNeverSubmit() async throws {
        let fixture = try await eligibleMember()
        let app = clipboard(fixture)
        app.pasted(entry: ManualPasteAction.entryHome, text: "邀请码 K7M3QX")
        XCTAssertNil(app.result)
        app.pasted(entry: ManualPasteAction.entryHome, text: "邀请码 K7M2QX")
        let id = try XCTUnwrap(app.result?.id)
        try fixture.switchAccount(to: "user-b")
        app.confirmInvite(id)
        await settle()
        XCTAssertTrue(requests("POST", "/v1/me/inviter").isEmpty)
        XCTAssertNil(fixture.login.pendingInvite.peek())
    }

    func testInviteRateLimitSharedBetweenPasteAndPage() async throws {
        script.fail("POST /v1/me/inviter", 42901, headers: ["Retry-After": "30"])
        let fixture = try await eligibleMember()
        let app = clipboard(fixture)
        app.pasted(entry: ManualPasteAction.entryHome, text: "邀请码 K7M2QX")
        let id = try XCTUnwrap(app.result?.id)
        app.confirmInvite(id)
        await waitUntil("邀请接口没有进入禁用期") { fixture.me.inviteBindGate.active }
        let attempt = await fixture.me.bindInviter("ABCD23", key: UUID().uuidString, owner: fixture.me.currentIdentity)
        XCTAssertEqual(attempt, .failure(AppShareTexts().text("error.42901")))
        XCTAssertEqual(requests("POST", "/v1/me/inviter").count, 1)
        XCTAssertFalse(fixture.me.inviteBound)
    }

    func testDismissedInvitationUsesIndependentWindowAndClearsOnWithdrawal() throws {
        let fixture = make(account: nil)
        let app = clipboard(fixture)
        let text = "邀请码 K7M2QX"
        app.pasted(entry: ManualPasteAction.entryHome, text: text)
        app.dismissResult(try XCTUnwrap(app.result?.id))
        app.pasted(entry: ManualPasteAction.entryHome, text: text)
        XCTAssertNil(app.result)
        app.privacyChanged(.basicMode)
        XCTAssertTrue(app.inviteHistory.stamps().isEmpty)
        XCTAssertTrue(app.history.stamps().isEmpty)
    }

    func testIndependentWindowExpiresAfterOneDayAndRepeatedReadsDoNotExtendIt() {
        let store = MemoryClipboardHashStore()
        var now: Int64 = 1
        let products = PromptHistory(clock: { now }, store: store)
        let invites = PromptHistory(clock: { now }, store: store, category: .invite)
        products.record("hash")
        XCTAssertFalse(invites.recentlyPrompted("hash"))
        invites.record("hash")
        now += 86_399_999
        XCTAssertTrue(invites.recentlyPrompted("hash"))
        now += 1
        XCTAssertFalse(invites.recentlyPrompted("hash"))
    }
}
