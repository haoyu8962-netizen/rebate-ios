import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 文案勾选与编辑覆盖（F3）、大图预览（F4）、系统分享交接（F6）、物料解析。
@MainActor
final class ShareCopyPreviewHandoffTests: ShareControllerTestCase {
    // MARK: - F3 文案

    /// 勾选按声明顺序拼可改部分，末尾固定口令行与口径句；固定段不能取消；编辑后改勾选先确认：取消保留编辑与勾选，确认按勾选重新生成。
    func testCopyTicksEditAndOverwriteConfirm() async {
        let rig = rig()
        await ready(rig)
        let controller = rig.controller
        XCTAssertEqual(controller.text, "T\nP\nPC\nC\ncopy TPWD\nBASIS")
        controller.requestToggle(.preCouponLine)
        controller.requestToggle(.tpwdLine)
        XCTAssertEqual(controller.text, "T\nP\nC\ncopy TPWD\nBASIS", "固定段不能取消")
        controller.beginEdit()
        XCTAssertEqual(controller.editBuffer, "T\nP\nC")
        XCTAssertFalse(controller.canAct, "编辑中不能复制、分享")
        controller.requestToggle(.title)
        XCTAssertEqual(controller.copy?.ticked.contains(.title), true, "编辑中不能改勾选")
        controller.editBuffer = "Hello"
        controller.finishEdit()
        XCTAssertEqual(controller.text, "Hello\ncopy TPWD\nBASIS", "编辑只改可改部分，末尾固定")
        controller.requestToggle(.couponLine)
        XCTAssertEqual(controller.pendingOverwrite, .couponLine)
        controller.cancelOverwrite()
        XCTAssertNil(controller.pendingOverwrite)
        XCTAssertEqual(controller.text, "Hello\ncopy TPWD\nBASIS", "取消：编辑保留")
        XCTAssertEqual(controller.copy?.ticked.contains(.couponLine), true, "取消：勾选不变")
        controller.requestToggle(.couponLine)
        controller.confirmOverwrite()
        XCTAssertEqual(controller.text, "T\nP\ncopy TPWD\nBASIS", "确认：按勾选重新生成，编辑不保留")
        XCTAssertEqual(controller.copy?.isEdited, false)
        XCTAssertEqual(controller.code, "TPWD")
    }

    /// default_text 里取不出口径句时按有券补 price_basis；没有口令（京东）时口令卡与「只复制」用分享短链。
    func testBasisFallbackAndLinkCodeWithoutTpwd() {
        var object = Self.materials(tpwd: nil)
        object["copy"] = [
            "default_text": "T\nP", "parts": ["title": "T", "price_line": "P", "link_line": "L"],
            "include_default": ["title", "price_line", "link_line"],
        ]
        let parsed = ShareMaterials.parse(try? JSONSerialization.data(withJSONObject: object))
        XCTAssertNotNil(parsed)
        guard let parsed else { return }
        XCTAssertNil(parsed.basisLine)
        XCTAssertFalse(parsed.hasCoupon)
        let draft = ShareCopyDraft(materials: parsed)
        XCTAssertEqual(draft.text(parsed, fallbackBasis: "basis-general"), "T\nP\nL\nbasis-general")
        XCTAssertEqual(parsed.tpwd ?? parsed.shareUrl, "https://s.test/S1")
    }

    // MARK: - F4 预览

    /// 开关大图预览前后：选择、序号、已编辑文案都不变；预览里勾选与网格同一份；只看大图不发请求。
    func testPreviewKeepsSelectionAndEditedCopy() async {
        let rig = rig()
        await ready(rig)
        let controller = rig.controller
        controller.toggleImage(1)
        controller.beginEdit()
        controller.editBuffer = "Edited"
        controller.finishEdit()
        let selection = controller.selection
        let text = controller.text
        controller.openPreview(1)
        XCTAssertEqual(controller.previewIndex, 1)
        controller.showPreview(0)
        XCTAssertEqual(controller.previewIndex, 0, "左右滑切换")
        controller.showPreview(5)
        XCTAssertEqual(controller.previewIndex, 0, "越界不切")
        controller.closePreview()
        XCTAssertNil(controller.previewIndex)
        XCTAssertEqual(controller.selection, selection)
        XCTAssertEqual(controller.text, text)
        XCTAssertEqual(controller.text, "Edited\ncopy TPWD\nBASIS")
        controller.openPreview(1)
        controller.toggleImage(1)
        controller.closePreview()
        XCTAssertEqual(controller.selection.order, [0], "预览里取消的就是网格里那一格")
        XCTAssertEqual(shareCalls(rig.api).count, 1, "预览、选图、编辑都不发请求")
    }

    // MARK: - F6 系统分享交接

    /// 交接载荷：图片按勾选先后写成临时文件（字节与本页显示的同一份），文字为当前文案（含编辑）；取消不改页面状态。
    func testHandoffPayloadOrderTextAndCancelKeepsState() async throws {
        let rig = rig()
        await ready(rig)
        let controller = rig.controller
        controller.toggleImage(0)
        controller.toggleImage(1)
        controller.toggleImage(0)
        controller.beginEdit()
        controller.editBuffer = "Mine"
        controller.finishEdit()
        XCTAssertTrue(controller.startHandoff())
        let request = try XCTUnwrap(controller.handoff)
        XCTAssertEqual(request.text, "Mine\ncopy TPWD\nBASIS")
        XCTAssertEqual(request.files.count, 2)
        XCTAssertEqual(try Data(contentsOf: request.files[0]), Self.blue, "第 1 个是先勾的蓝图")
        XCTAssertEqual(try Data(contentsOf: request.files[1]), Self.red)
        XCTAssertEqual(request.files.map(\.pathExtension), ["png", "png"])
        XCTAssertEqual(request.items.count, 3, "图片在前、文字在后")
        XCTAssertEqual(request.items.last as? String, request.text)
        XCTAssertFalse(controller.startHandoff(), "面板开着时不重复交接")

        let selection = controller.selection
        controller.finishHandoff(request.id, outcome: .cancelled)
        XCTAssertNil(controller.handoff)
        XCTAssertEqual(controller.lastHandoffOutcome, .cancelled)
        XCTAssertEqual(controller.selection, selection, "取消后选择不变")
        XCTAssertEqual(controller.text, "Mine\ncopy TPWD\nBASIS", "取消后文案不变")
        XCTAssertEqual(controller.phase, .ready)
        XCTAssertEqual(shareCalls(rig.api).count, 1, "交接不发请求、不新建分享")
    }

    /// 没有选图时只交文字；编辑中不能交接；离开页面删掉写过的临时文件。
    func testHandoffWithoutImagesIsTextOnlyAndLeaveRemovesFiles() async throws {
        let rig = rig()
        await ready(rig)
        let controller = rig.controller
        controller.beginEdit()
        XCTAssertFalse(controller.startHandoff(), "编辑中不能分享")
        controller.cancelEdit()
        controller.toggleImage(0)
        XCTAssertTrue(controller.selection.isEmpty)
        XCTAssertTrue(controller.startHandoff())
        let textOnly = try XCTUnwrap(controller.handoff)
        XCTAssertEqual(textOnly.files, [], "没选图只交文字")
        XCTAssertEqual(textOnly.items.count, 1)
        controller.finishHandoff(textOnly.id, outcome: .completed)
        controller.toggleImage(1)
        XCTAssertTrue(controller.startHandoff())
        let withImage = try XCTUnwrap(controller.handoff)
        XCTAssertTrue(FileManager.default.fileExists(atPath: withImage.files[0].path))
        controller.finishHandoff(withImage.id, outcome: .completed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: withImage.files[0].path), "面板关掉后文件留到下一次交接或离开")
        controller.leave()
        XCTAssertFalse(FileManager.default.fileExists(atPath: withImage.files[0].path), "离开页面删掉临时文件")
    }

    /// 物料解析：poster_url 非空时第 1 格是海报，其后 images 原样顺序；null 段不出现；口径句取自 default_text。
    func testMaterialsParsePosterFirstAndDropsNullParts() {
        var object = Self.materials()
        object["poster_url"] = "https://img.test/poster.png"
        let parsed = ShareMaterials.parse(try? JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(parsed?.materials.map(\.url), ["https://img.test/poster.png"] + Self.urls)
        XCTAssertEqual(parsed?.materials.map(\.isPoster), [true, false, false])
        XCTAssertNil(parsed?.parts[.linkLine])
        XCTAssertEqual(parsed?.optionalParts, [.title, .priceLine, .preCouponLine, .couponLine])
        XCTAssertEqual(parsed?.fixedParts, [.tpwdLine])
        XCTAssertEqual(parsed?.basisLine, "BASIS")
        XCTAssertEqual(parsed?.estPromo, ShareEstPromo(minFen: 210, maxFen: 210, basis: "normal"))
        XCTAssertNil(ShareMaterials.parse(Data("{}".utf8)), "缺必填按生成失败")
    }
}
