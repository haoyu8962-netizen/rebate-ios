import Clipboard
@testable import Couli
import Router
import SwiftUI
import UIKit
import XCTest

/// 只使用合成的商品文案、原有假平台和假剪贴板，经生产页面的无障碍动作验证逐条纠错。
extension ClipboardWiringTests {
    private var firstOffer: String {
        "https://e.tb.cn/h.Demo01"
    }

    private var secondOffer: String {
        "https://u.jd.com/Other02"
    }

    private func correctionFixture(onSearch: Bool = false) throws -> (Fixture, RebateLookup) {
        let fixture = make()
        fixture.clipboard.sceneActive()
        if onSearch {
            fixture.routing.router.open(RouteRequest(route: "Search", from: .inApp))
        }
        fixture.clipboard.beginLookup()
        return try (fixture, XCTUnwrap(fixture.clipboard.lookup))
    }

    private func mountCorrection(_ fixture: Fixture, _ draft: RebateLookup) async -> A11yCanvas {
        let view = RebateLookupView(clipboard: fixture.clipboard, draft: draft)
        let canvas = A11yCanvas(AnyView(view), width: 375, height: 1400)
        await canvas.pump()
        return canvas
    }

    private func correctionEditor(_ view: UIView) -> UITextView? {
        if let editor = view as? UITextView, editor.isFirstResponder {
            return editor
        }
        for subview in view.subviews {
            if let editor = correctionEditor(subview) {
                return editor
            }
        }
        return nil
    }

    private func tapCorrection(_ identifier: String, in canvas: A11yCanvas) async throws {
        let target = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == identifier }, identifier)
        XCTAssertTrue(A11yTree.activate(target), identifier)
        await canvas.pump()
    }

    func testLookupCorrectionSelectsOnlyTheMatchedUTF16RangeAndDropsPreviousChoiceOnEdit() async throws {
        try A11yTree.enable(self)
        let (fixture, draft) = try correctionFixture()
        let prefix = "\n\n🍎「苹果」 \(firstOffer)\r\n\(firstOffer)\n\n  "
        let suffix = " 「咖啡豆」\n\n"
        draft.edit(prefix + secondOffer + suffix)
        _ = draft.prepare(rules: .defaults, domains: [])
        draft.rows = [
            ParseRow(card: nil, errorCode: ParseResultAction.unsupported, hitRaw: firstOffer),
            ParseRow(card: nil, errorCode: ParseResultAction.unrecognized, hitRaw: secondOffer),
        ]
        draft.selectedRow = 0
        let revision = draft.revision
        let canvas = await mountCorrection(fixture, draft)
        defer { canvas.close() }
        try await tapCorrection("lookup.modify.1", in: canvas)
        let editor = try XCTUnwrap(correctionEditor(canvas.window))
        XCTAssertEqual(editor.selectedRange, NSRange(location: prefix.utf16.count, length: secondOffer.utf16.count))
        XCTAssertEqual(draft.revision, revision, "只选择不修改原文或清除其他结果")
        editor.insertText("修正链接")
        await canvas.pump()
        XCTAssertEqual(draft.input, prefix + "修正链接" + suffix)
        XCTAssertTrue(draft.rows.isEmpty)
        XCTAssertNil(draft.selectedRow)
        XCTAssertGreaterThan(draft.revision, revision)
        XCTAssertEqual(fixture.clipboard.readCount, 0)
        XCTAssertEqual(fixture.clipboard.parseCount, 0)
    }

    func testLookupCorrectionSearchUsesOnlyTappedTitleAndNeverNeighborOrLink() async throws {
        try A11yTree.enable(self)
        for (suffix, expected) in [("「咖啡豆」", "咖啡豆"), ("", ""), ("「https://e.tb.cn/h.Bad」", "")] {
            let (fixture, draft) = try correctionFixture(onSearch: true)
            let id = try XCTUnwrap(fixture.routing.router.path.last?.id)
            var filled: String?
            fixture.clipboard.bindSearchFill(id) { filled = $0 }
            draft.edit("「第一件」 \(firstOffer)\n\n  \(secondOffer) \(suffix)")
            _ = draft.prepare(rules: .defaults, domains: [])
            draft.rows = [
                ParseRow(card: nil, errorCode: ParseResultAction.unrecognized, hitRaw: secondOffer),
                ParseRow(card: nil, errorCode: ParseResultAction.unsupported, hitRaw: firstOffer),
            ]
            let canvas = await mountCorrection(fixture, draft)
            defer { canvas.close() }
            try await tapCorrection("lookup.byName.0", in: canvas)
            XCTAssertEqual(filled, expected)
            XCTAssertNil(fixture.clipboard.lookup)
            XCTAssertEqual(fixture.clipboard.readCount, 0)
            XCTAssertEqual(fixture.clipboard.parseCount, 0)
        }
    }

    func testLookupCorrectionSingleUnrecognizedRetainsKnownPlatformWithoutDefaultQuery() async throws {
        try A11yTree.enable(self)
        let (fixture, draft) = try correctionFixture()
        fixture.api.reply = .inline(code: ParseResultAction.unrecognized)
        draft.edit(firstOffer)
        fixture.clipboard.queryLookup(draft)
        await fixture.clipboard.waitForParse()
        let canvas = await mountCorrection(fixture, draft)
        defer { canvas.close() }
        try await tapCorrection("lookup.byName.single", in: canvas)
        let destination = try XCTUnwrap(fixture.routing.router.path.last)
        XCTAssertEqual(destination.route, "Search")
        XCTAssertEqual(destination.params["platform"]?.stringValue, "taobao")
        XCTAssertNil(destination.params["q"])
        XCTAssertEqual(fixture.clipboard.readCount, 0)
        XCTAssertEqual(fixture.api.bodies.count, 1)
    }

    func testLookupCorrectionPreservesLocalUnknownBetweenTwoAllowedLinksWithoutUploadingIt() async throws {
        try A11yTree.enable(self)
        let (fixture, draft) = try correctionFixture()
        let prefix = "\n" + firstOffer + "\n\n"
        let rejected = "错误项🦊"
        let suffix = "\n" + secondOffer
        draft.edit(prefix + rejected + suffix)
        fixture.clipboard.queryLookup(draft)
        await fixture.clipboard.waitForParse()
        XCTAssertEqual(fixture.api.bodies.count, 1)
        let payload = try XCTUnwrap(fixture.api.bodies.first)
        XCTAssertFalse(payload.contains("错误项"))
        let canvas = await mountCorrection(fixture, draft)
        defer { canvas.close() }
        try await tapCorrection("lookup.modify.local.2", in: canvas)
        let editor = try XCTUnwrap(correctionEditor(canvas.window))
        XCTAssertEqual(editor.selectedRange, NSRange(location: prefix.utf16.count, length: rejected.utf16.count))
        editor.insertText("https://item.example.invalid/replacement")
        await canvas.pump()
        XCTAssertEqual(draft.input, prefix + "https://item.example.invalid/replacement" + suffix)
        XCTAssertTrue(draft.rows.isEmpty)
        XCTAssertEqual(fixture.api.bodies.count, 1)
        XCTAssertEqual(fixture.clipboard.readCount, 0)
    }

    func testLookupCorrectionShareHubUsesTheSameEditorAndRejectsOldActions() async throws {
        try A11yTree.enable(self)
        let fixture = make()
        fixture.state.guest = false
        fixture.clipboard.sceneActive()
        let hub = RouteDestination(route: AppShare.hub)
        let router = fixture.routing.router
        router.path = [hub]
        fixture.clipboard.beginShareSelection(hub.id.uuidString)
        let draft = try XCTUnwrap(fixture.clipboard.lookup)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = HomeAppFixture.make(suiteName: suiteName, defaults: defaults, storageRoot: root)
        let share = AppShare(network: app.network, router: router, lifetimes: WebRouteLifetimes(router: router))
        let prefix = "\n" + firstOffer + "\n\n"
        draft.edit(prefix + secondOffer + " 「普洱茶」")
        _ = draft.prepare(rules: .defaults, domains: [])
        let row = ParseRow(card: nil, errorCode: ParseResultAction.unsupported, hitRaw: secondOffer)
        draft.rows = [row]
        let oldIssue = draft.issue(for: row, id: "0")
        let view = ScrollView { RebateLookupView(clipboard: fixture.clipboard, draft: draft, share: share) }
        let canvas = A11yCanvas(AnyView(view), width: 320, height: 1000, size: .accessibility2)
        defer { canvas.close() }
        await canvas.pump()
        XCTAssertTrue(A11yTree.elements(canvas.root).contains { $0.id == "hub.parse" })
        try await tapCorrection("lookup.modify.0", in: canvas)
        let editor = try XCTUnwrap(correctionEditor(canvas.window))
        XCTAssertEqual(editor.selectedRange, NSRange(location: prefix.utf16.count, length: secondOffer.utf16.count))
        editor.insertText("修正")
        await canvas.pump()
        fixture.clipboard.lookupSearch(draft, issue: oldIssue)
        XCTAssertTrue(fixture.clipboard.lookup === draft)
        XCTAssertTrue(draft.rows.isEmpty)
        XCTAssertEqual(router.path.last?.id, hub.id)
        XCTAssertEqual(fixture.clipboard.readCount, 0)
        XCTAssertTrue(fixture.api.bodies.isEmpty)
    }

    func testLookupCorrectionSameLineTitlesArePairedOnlyWhenUnambiguous() {
        let urls = [firstOffer, secondOffer]
        for text in [
            "「苹果」 \(firstOffer) 「牛奶」 \(secondOffer)",
            "\(firstOffer) 「苹果」 \(secondOffer) 「牛奶」",
        ] {
            let sources = LookupSources(text, accepted: urls, domains: [])
            XCTAssertEqual(sources.links.map { $0.title(in: text) }, ["苹果", "牛奶"])
            XCTAssertTrue(sources.local.isEmpty)
        }
        let rich = "「苹果，富士」 \(firstOffer)；\(secondOffer) 「茶、水」"
        let products = LookupSources(rich, accepted: urls, domains: [])
        XCTAssertEqual(products.links.map { $0.title(in: rich) }, ["苹果，富士", "茶、水"])
        XCTAssertTrue(products.local.isEmpty)
        let ambiguous = "\(firstOffer) 「没有确定归属」 \(secondOffer)"
        let uncertain = LookupSources(ambiguous, accepted: urls, domains: [])
        XCTAssertTrue(uncertain.links.allSatisfy { $0.title(in: ambiguous) == nil })
        let mixed = "\(firstOffer)  错误项🦊  \(secondOffer)"
        let located = LookupSources(mixed, accepted: urls, domains: [])
        XCTAssertEqual(located.local.map { (mixed as NSString).substring(with: $0.range) }, ["错误项🦊"])
        let separate = "\(firstOffer)\n「茶叶」"
        let one = LookupSources(separate, accepted: [firstOffer], domains: [])
        XCTAssertEqual(one.links.first?.title(in: separate), "茶叶")
    }

    func testLookupCorrectionLocalRejectionSelectsUnrecognizedTextWithoutRequest() async throws {
        try A11yTree.enable(self)
        let (fixture, draft) = try correctionFixture()
        let token = "😸待修改"
        draft.edit("\n\n  " + token + "\r\n")
        fixture.clipboard.queryLookup(draft)
        let canvas = await mountCorrection(fixture, draft)
        defer { canvas.close() }
        try await tapCorrection("lookup.modify.single", in: canvas)
        let editor = try XCTUnwrap(correctionEditor(canvas.window))
        XCTAssertEqual(editor.selectedRange, NSRange(location: 4, length: token.utf16.count))
        draft.edit(secondOffer)
        await canvas.pump()
        XCTAssertEqual(editor.text, secondOffer, "系统粘贴回填后，选区所在输入框应同步显示新原文")
        try await tapCorrection("lookup.clear", in: canvas)
        XCTAssertTrue(editor.text.isEmpty)
        XCTAssertTrue(draft.input.isEmpty)
        XCTAssertEqual(fixture.clipboard.readCount, 0)
        XCTAssertEqual(fixture.api.bodies.count, 0)
    }
}
