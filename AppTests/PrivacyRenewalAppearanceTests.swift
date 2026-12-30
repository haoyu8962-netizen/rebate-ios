@testable import Couli
import CouliNetwork
import Foundation
import Privacy
import SwiftUI
import UIKit
import XCTest

final class PrivacyRenewalAppearanceTests: MeTestCase {
    func testLightToDarkKeepsTheOpenPolicyAtItsReadingPosition() async throws {
        try await exercise(from: .light, to: .dark, phase: .reading("privacy"))
    }

    func testDarkToLightKeepsTheSecondDecisionAndReturnFromRereading() async throws {
        try await exercise(from: .dark, to: .light, phase: .second)
    }

    private func exercise(from original: UIUserInterfaceStyle, to target: UIUserInterfaceStyle,
                          phase: PrivacyRenewal.Phase) async throws {
        let fixture = try fixtureWithLongPolicy()
        let privacy = fixture.routing.privacy
        let renewal = privacy.renewal
        let owner = fixture.network.ownershipNow()
        let host = try RenewalWindowHost(renewal: renewal, style: original)
        defer { host.close() }
        try await host.showForm()
        let pending = Task { @MainActor in
            await renewal.resolve(owner, network: fixture.network, privacy: privacy)
        }
        defer { pending.cancel(); renewal.invalidate() }
        let page = try await host.openPage(renewal, style: original)
        let root = try XCTUnwrap(page.rootViewController)
        let reader = try await positionReader(in: root, renewal: renewal, phase: phase)
        let position = reader?.contentOffset.y
        let blocks = renewal.article?.blocks.map(\.text)
        host.checkFormAndNeighbors()
        assertPending(fixture, owner: owner, phase: phase)

        await host.changeStyle(to: target, page: page, root: root)
        host.checkPage(page, root: root, style: target)
        host.checkFormAndNeighbors()
        assertPending(fixture, owner: owner, phase: phase)
        XCTAssertEqual(renewal.article?.blocks.map(\.text), blocks)
        if let reader, let position {
            XCTAssertTrue(reader.window === page)
            XCTAssertEqual(reader.contentOffset.y, position, accuracy: 1)
            XCTAssertEqual(renewal.article?.version, 2)
            renewal.finishedReading()
            XCTAssertEqual(renewal.phase, .first)
        } else {
            renewal.open(.privacyPolicy)
            await waitUntil { self.longReader(in: root.view) != nil }
            XCTAssertEqual(renewal.article?.version, 2)
            renewal.finishedReading()
            XCTAssertEqual(renewal.phase, .second)
        }
        host.checkPage(page, root: root, style: target)
        assertPending(fixture, owner: owner, phase: phase == .second ? .second : .first)

        renewal.invalidate()
        let granted = await pending.value
        XCTAssertFalse(granted)
        await host.checkDismissal(of: page)
        XCTAssertEqual(renewal.waiting, 0)
        XCTAssertEqual(renewal.phase, .idle)
        XCTAssertTrue(requests("POST", "/v1/consents").isEmpty)
    }

    private func fixtureWithLongPolicy() throws -> MeAppFixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let paragraphs = (1...72).map { index in
            #"{"type":"paragraph","content":[{"type":"text","text":"合成协议第\#(index)段"}]}"#
        }
        let body = #"{"type":"doc","content":[\#(paragraphs.joined(separator: ","))]}"#
        let library = try PublishedFixture.library(in: directory, fetch: { type in
            try? PublishedFixture.publication(type, version: 2, body: body)
        })
        let fixture = MeAppFixture.make(suiteName: suiteName, defaults: defaults, agreements: library)
        fixture.privacyStore.consentedAtMillis = 99
        return fixture
    }

    private func positionReader(in root: UIViewController, renewal: PrivacyRenewal,
                                phase: PrivacyRenewal.Phase) async throws -> UIScrollView? {
        await waitUntil("协议长文没有呈现") { self.longReader(in: root.view) != nil }
        let reader = try XCTUnwrap(longReader(in: root.view))
        XCTAssertEqual(renewal.article?.version, 2)
        XCTAssertEqual(renewal.article?.blocks.map(\.text), (1...72).map { "合成协议第\($0)段" })
        if phase == .second {
            renewal.finishedReading()
            XCTAssertEqual(renewal.phase, .first)
            renewal.disagree()
            await waitUntil("尚未离开正文进入二次选择") { reader.window == nil && renewal.phase == .second }
            return nil
        }
        reader.setContentOffset(CGPoint(x: reader.contentOffset.x, y: 180), animated: false)
        await waitUntil { reader.contentOffset.y > 100 }
        return reader
    }

    private func longReader(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.window != nil, scroll.bounds.height > 0,
           scroll.contentSize.height > scroll.bounds.height + 300 {
            return scroll
        }
        for child in view.subviews {
            if let found = longReader(in: child) {
                return found
            }
        }
        return nil
    }

    private func assertPending(_ fixture: MeAppFixture, owner: RequestOwnership, phase: PrivacyRenewal.Phase) {
        let privacy = fixture.routing.privacy
        XCTAssertEqual(privacy.renewal.phase, phase)
        XCTAssertTrue(privacy.renewal.active)
        XCTAssertEqual(privacy.renewal.waiting, 1)
        XCTAssertEqual(privacy.state.decision, .consented)
        XCTAssertEqual(fixture.privacyStore.consentedVersion, "1")
        XCTAssertEqual(fixture.privacyStore.consentedAgreementVersion, "1")
        XCTAssertEqual(fixture.privacyStore.consentedAtMillis, 99)
        XCTAssertEqual(fixture.network.ownershipNow(), owner)
        XCTAssertTrue(requests("POST", "/v1/consents").isEmpty)
    }
}

@MainActor
private final class RenewalWindowHost {
    let source: UIWindow
    private let scene: UIWindowScene
    private let previous: UIWindow?
    private let neighbor: UIWindow
    private let controls: [(UIWindow, UIUserInterfaceStyle)]
    private let form = UIViewController()
    private let draft = UITextField()
    private let choice = UISegmentedControl(items: ["甲", "乙"])

    init(renewal: PrivacyRenewal, style: UIUserInterfaceStyle) throws {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = try XCTUnwrap(scenes.first { $0.activationState == .foregroundActive })
        scene = active
        previous = active.keyWindow
        source = UIWindow(windowScene: active)
        let other = UIWindow(windowScene: active)
        neighbor = other
        // 总有独立对照窗。其它已连接场景仅只读核对，不申请新场景或修改其窗口。
        other.overrideUserInterfaceStyle = style
        other.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue - 1)
        other.rootViewController = UIViewController()
        other.isUserInteractionEnabled = false
        other.isHidden = false
        let external = scenes.filter { $0 !== active }.flatMap(\.windows).filter { !$0.isHidden }
        controls = ([other] + external).map { ($0, $0.overrideUserInterfaceStyle) }
        source.overrideUserInterfaceStyle = style
        let content = Color.clear.modifier(PrivacyRenewalOverlay(renewal: renewal))
        source.rootViewController = UIHostingController(rootView: content)
        source.makeKeyAndVisible()
    }

    func showForm() async throws {
        let root = try XCTUnwrap(source.rootViewController)
        await waitUntil { root.viewIfLoaded?.window === self.source && self.source.isKeyWindow }
        draft.text = "尚未提交的样例"
        choice.selectedSegmentIndex = 1
        let fields = UIStackView(arrangedSubviews: [draft, choice])
        fields.axis = .vertical
        fields.frame = CGRect(x: 16, y: 40, width: 240, height: 100)
        form.view.addSubview(fields)
        form.modalPresentationStyle = .pageSheet
        form.sheetPresentationController?.detents = [.medium()]
        form.sheetPresentationController?.prefersEdgeAttachedInCompactHeight = true
        root.present(form, animated: false)
        await waitUntil { self.form.viewIfLoaded?.window === self.source && !self.form.isBeingPresented }
        checkFormAndNeighbors()
    }

    func openPage(_ renewal: PrivacyRenewal, style: UIUserInterfaceStyle) async throws -> UIWindow {
        await waitUntil("补同意没有在本场景的原表单上方呈现") {
            guard let page = self.scene.keyWindow, page !== self.source else { return false }
            return renewal.phase == .reading("privacy") && page.rootViewController?.viewIfLoaded?.window === page
                && page.rootViewController?.viewIfLoaded?.accessibilityViewIsModal == true
        }
        let page = try XCTUnwrap(scene.keyWindow)
        let root = try XCTUnwrap(page.rootViewController)
        checkPage(page, root: root, style: style)
        return page
    }

    func changeStyle(to target: UIUserInterfaceStyle, page: UIWindow, root: UIViewController) async {
        // 只改源窗口，不主动刷新 SwiftUI、不改协议阶段，也不重新装载根控制器。
        source.overrideUserInterfaceStyle = target
        await waitUntil("原补同意窗口没有跟随主窗切换外观") {
            self.source.rootViewController?.viewIfLoaded?.traitCollection.userInterfaceStyle == target
                && page.overrideUserInterfaceStyle == target
                && root.viewIfLoaded?.traitCollection.userInterfaceStyle == target
        }
        await Task.yield()
    }

    func checkPage(_ page: UIWindow, root: UIViewController, style: UIUserInterfaceStyle) {
        XCTAssertTrue(scene.keyWindow === page)
        XCTAssertTrue(page.windowScene === scene)
        XCTAssertTrue(page.rootViewController === root)
        XCTAssertTrue(root.viewIfLoaded?.window === page)
        XCTAssertTrue(root.viewIfLoaded?.accessibilityViewIsModal == true)
        XCTAssertFalse(page.isHidden)
        XCTAssertGreaterThan(page.windowLevel.rawValue, source.windowLevel.rawValue)
        XCTAssertEqual(source.overrideUserInterfaceStyle, style)
        XCTAssertEqual(page.overrideUserInterfaceStyle, style)
        XCTAssertEqual(root.viewIfLoaded?.traitCollection.userInterfaceStyle, style)
    }

    func checkFormAndNeighbors() {
        XCTAssertTrue(source.rootViewController?.presentedViewController === form)
        XCTAssertTrue(draft.window === source)
        XCTAssertTrue(choice.window === source)
        XCTAssertEqual(draft.text, "尚未提交的样例")
        XCTAssertEqual(choice.selectedSegmentIndex, 1)
        for (window, style) in controls {
            XCTAssertEqual(window.overrideUserInterfaceStyle, style)
        }
    }

    func checkDismissal(of page: UIWindow) async {
        await waitUntil("补同意退出后未恢复原表单") {
            page.isHidden && page.windowScene == nil && page.rootViewController == nil && self.source.isKeyWindow
        }
        checkFormAndNeighbors()
    }

    func close() {
        source.rootViewController?.dismiss(animated: false)
        for window in [source, neighbor] {
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
        }
        if let previous, previous.windowScene === scene, !previous.isHidden {
            previous.makeKey()
        }
    }
}
