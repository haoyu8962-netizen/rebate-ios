import ClientCore
@testable import Couli
import DesignSystem
import Foundation
@testable import Product
import XCTest

/// UI 路由共用一份 AppPermissions。所有系统调用都注入替身，禁止真实授权、跳设置或读取相册。
@MainActor
final class PermissionAlertsTests: XCTestCase {
    private var requests: [String] = []
    private var settings = 0
    private var valid = true

    private func fixture(_ status: String = PermissionStatusRaw.notAsked) -> AppPermissions {
        let file = ClientFile(name: UUID().uuidString, baseDirectory: FileManager.default.temporaryDirectory)
        return AppPermissions(file: file, status: { _ in status }, systemRequest: { permission in
            self.requests.append(permission)
            return PermissionStatusRaw.unavailable
        }, goToSettings: { self.settings += 1 })
    }

    func testSaveFeedbackMatchesOutcomeAndNeverCoversSettingsGuide() {
        func result(_ key: String, guide: Bool = false) -> CouliToastMessage? {
            ProductShareSave.feedback(key, message: "结果", guide: guide)
        }
        XCTAssertNil(result("share.save_images.failed", guide: true))
        XCTAssertEqual(result("share.save_images.failed")?.icon, .warning)
        XCTAssertEqual(result("share.save_images.partial")?.icon, .warning)
        XCTAssertEqual(result("share.saved")?.icon, .success)
        XCTAssertEqual(result("share.save_images.dedup_one")?.icon, .info)
        XCTAssertEqual(result("share.save_images.dedup_all")?.icon, .info)
    }

    private func pending(_ permissions: AppPermissions) async throws -> UUID {
        for _ in 0..<100 where permissions.rationale == nil {
            await Task.yield()
        }
        return try XCTUnwrap(permissions.rationale?.id)
    }

    func testSystemDismissalNeverApprovesOrConsumesAnotherRationale() async throws {
        let permissions = fixture()
        let first = Task { await permissions.request("photos") }
        defer { first.cancel() }
        let old = try await pending(permissions)
        permissions.cancelRationale(old)
        let result = await first.value
        XCTAssertEqual(result.resultRaw, PermissionResultRaw.cancelled)
        XCTAssertNil(permissions.rationale)
        XCTAssertTrue(requests.isEmpty)

        let next = Task { await permissions.request("push") }
        defer { next.cancel() }
        let current = try await pending(permissions)
        XCTAssertNotEqual(old, current)
        permissions.continueFromRationale(old)
        permissions.cancelRationale(old)
        XCTAssertEqual(permissions.rationale?.id, current)
        XCTAssertTrue(requests.isEmpty)
        permissions.continueFromRationale(current)
        permissions.cancelRationale(current)
        let finished = await next.value
        XCTAssertEqual(finished.resultRaw, PermissionResultRaw.unavailable)
        XCTAssertEqual(requests, ["push"])
    }

    func testLeavingPreviewCancelsAndLateCallbacksCannotGrant() async throws {
        let permissions = fixture()
        let preview = UUID()
        permissions.showPreview(preview)
        let task = Task { await permissions.request("photos") }
        defer { task.cancel() }
        let prompt = try await pending(permissions)
        permissions.leave(nil)
        permissions.leave(UUID())
        XCTAssertEqual(permissions.rationale?.id, prompt, "背景页或旧预览消失不影响当前预览")
        permissions.leave(preview)
        permissions.continueFromRationale(prompt)
        let answer = await task.value
        XCTAssertEqual(answer.resultRaw, PermissionResultRaw.cancelled)
        XCTAssertNil(permissions.previewID)
        XCTAssertNil(permissions.rationale)
        XCTAssertTrue(requests.isEmpty)
    }

    func testEnteringPreviewBetweenContinueAndSystemRequestInvalidatesOldContext() async throws {
        let permissions = fixture()
        let first = Task { await permissions.request("photos") }
        defer { first.cancel() }
        let prompt = try await pending(permissions)
        permissions.continueFromRationale(prompt)
        permissions.showPreview(UUID())
        let result = await first.value
        XCTAssertEqual(result.resultRaw, PermissionResultRaw.cancelled)
        XCTAssertTrue(requests.isEmpty)
    }

    func testInvalidSessionBeforeContinueNeverPrompts() async throws {
        let permissions = fixture()
        let task = Task { await permissions.request("photos", isValid: { self.valid }) }
        defer { task.cancel() }
        let id = try await pending(permissions)
        valid = false
        permissions.continueFromRationale(id)
        let result = await task.value
        XCTAssertEqual(result.resultRaw, PermissionResultRaw.cancelled)
        XCTAssertTrue(requests.isEmpty)
    }

    func testOnlyCurrentSettingsGuideOpensSettingsOnce() async throws {
        let permissions = fixture(PermissionStatusRaw.permanentlyDenied)
        _ = await permissions.request("photos")
        let old = try XCTUnwrap(permissions.settingsGuide?.id)
        let overlapping = await permissions.request("push")
        XCTAssertEqual(overlapping.resultRaw, PermissionResultRaw.cancelled)
        let preview = UUID()
        permissions.showPreview(preview)
        XCTAssertNil(permissions.settingsGuide)
        _ = await permissions.request("push")
        let id = try XCTUnwrap(permissions.settingsGuide?.id)
        permissions.openSettings(old)
        permissions.dismissSettingsGuide(old)
        XCTAssertEqual(permissions.settingsGuide?.id, id)
        XCTAssertEqual(settings, 0)
        permissions.openSettings(id)
        permissions.openSettings(id)
        XCTAssertEqual(settings, 1)
        XCTAssertNil(permissions.settingsGuide)
        _ = await permissions.request("photos")
        let dismissed = try XCTUnwrap(permissions.settingsGuide?.id)
        permissions.leave(preview)
        permissions.openSettings(dismissed)
        XCTAssertEqual(settings, 1)
        XCTAssertNil(permissions.settingsGuide)
        XCTAssertTrue(requests.isEmpty)
    }
}
