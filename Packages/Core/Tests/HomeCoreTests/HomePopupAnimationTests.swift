import Foundation
@testable import HomeCore
import XCTest

@MainActor
final class HomePopupAnimationTests: HomeRigTestCase {
    private let image = "https://img.example.com/popup.png"
    private let digest = String(repeating: "a", count: 64)

    private func pageWithMotion() throws -> [String: Any] {
        var popup = HomeKit.popup()
        var props = try XCTUnwrap(popup["props"] as? [String: Any])
        props["lottie"] = ["url": "https://img.example.com/media/\(digest).json", "sha256": digest]
        popup["props"] = props
        return HomeKit.page(version: 82, [HomeKit.activity("act", titles: ["活动"]), popup])
    }

    func testNoOtherOriginUserInfoParametersOrUnverifiedFileName() {
        for address in [
            "https://elsewhere.example.com/\(digest).json", "http://img.example.com/\(digest).json",
            "https://name@img.example.com/\(digest).json", "https://img.example.com:81/\(digest).json",
            "https://img.example.com/\(digest).json?a=b", "https://img.example.com/\(digest).json#note",
            "https://img.example.com/other.json", "https://img.example.com/\(digest).lottie",
        ] {
            XCTAssertNil(HomePopupAnimation(["url": address, "sha256": digest], fallback: image), address)
        }
    }

    func testFallbackAloneControlsDisplayAndClickWorksOnce() async throws {
        rig.port?.setPage(HomeKit.ok(try pageWithMotion()))
        rig.images.hold(image)
        let controller = rig.controller(HomeKit.guest)
        controller.start()
        await waitFor("静态素材未开始下载") { self.rig.images.waiting(self.image) }
        XCTAssertEqual(rig.images.animations.map(\.digest), [digest])
        XCTAssertNil(controller.state.popup)
        rig.images.release(image, true)
        await controller.whenIdle()
        let popup = try XCTUnwrap(controller.state.popup)
        XCTAssertEqual(popup.animation?.digest, digest)
        controller.popupShown(popup.ticket)
        controller.tapPopup(popup.ticket)
        controller.tapPopup(popup.ticket)
        XCTAssertNil(controller.state.popup)
        XCTAssertEqual(rig.opened.map(\.target.route), ["AuthSheet"])
        XCTAssertEqual(rig.prefs.shownToday(sectionId: "popup", nowMs: rig.clock.now), 1)
    }

    func testNoAnimationInBasicModeOrNetworkPreparationInPreview() async throws {
        let page = try pageWithMotion()
        rig.port?.setPage(HomeKit.ok(page))
        let controller = rig.controller(HomeKit.basic)
        await rig.start(controller)
        XCTAssertNil(controller.state.popup)
        XCTAssertTrue(rig.images.animations.isEmpty)
        let preview = rig.controller(HomeKit.memberA, preview: true)
        preview.showDraft(HomeVectors.data(page))
        await preview.whenIdle()
        XCTAssertNotNil(preview.state.popup)
        XCTAssertTrue(rig.images.animations.isEmpty)
    }

    func testMissingFallbackDoesNotCountEvenWhenAnimationWasRequested() async throws {
        rig.images.fail(image)
        rig.port?.setPage(HomeKit.ok(try pageWithMotion()))
        let controller = rig.controller()
        await rig.start(controller)
        XCTAssertEqual(rig.images.animations.count, 1)
        XCTAssertNil(controller.state.popup)
        XCTAssertEqual(rig.prefs.shownToday(sectionId: "popup", nowMs: rig.clock.now), 0)
    }
}
