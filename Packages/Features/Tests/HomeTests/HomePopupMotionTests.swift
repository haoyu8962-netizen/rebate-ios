import Foundation
@testable import Home
import HomeCore
import Lottie
import UIKit
import XCTest

@MainActor
final class HomePopupMotionTests: XCTestCase {
    private let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 0)

    func testAuthenticClipAndDurationLimit() async throws {
        let sample = try HomeMotionFixture()
        let decoded = await HomeAnimationFile.verified(sample.data, source: sample.source)
        let file = try XCTUnwrap(decoded)
        XCTAssertEqual(file.animation.duration, 3, accuracy: 0.0001)
        XCTAssertTrue(file.images.isEmpty)
        let wrong = await HomeAnimationFile.verified(sample.data + Data(" ".utf8), source: sample.source)
        XCTAssertNil(wrong)
        let tooBig = try HomeMotionFixture(sample.data + Data(repeating: 32, count: HomePopupAnimation.maxBytes))
        let oversized = await HomeAnimationFile.verified(tooBig.data, source: tooBig.source)
        XCTAssertNil(oversized)
    }

    func testRejectsBrokenMetadataAndFileReferences() async throws {
        let invalid: [[String: Any]] = [
            ["op": 91], ["fr": 0], ["fr": true], ["ip": 90], ["w": 0], ["h": 2.5],
            ["layers": NSNull()], ["assets": false], ["assets": [["id": "a", "p": "https://example.com/a.png"]]],
            ["assets": [["id": "a", "p": "/file.png"]]], ["assets": [["id": "a", "p": "data:image/png;base64,bad"]]],
            ["assets": [["id": "a", "p": "data:audio/mp3;base64,QUFBQQ=="]]],
        ]
        for changes in invalid {
            let sample = try HomeMotionFixture(changes: changes)
            let decoded = await HomeAnimationFile.verified(sample.data, source: sample.source)
            XCTAssertNil(decoded, "\(changes)")
        }
    }

    func testMissingLayersAndUnplayableCompositionsUseFallback() async throws {
        let reference: [String: Any] = ["ty": 0, "refId": "box"]
        let recursive: [String: Any] = ["id": "box", "layers": [reference]]
        let invalid: [[String: Any]] = [
            ["layers": []], ["layers": [["ty": 6]]], ["layers": [reference]],
            ["layers": [reference], "assets": [recursive]],
        ]
        for changes in invalid {
            let sample = try HomeMotionFixture(changes: changes)
            let decoded = await HomeAnimationFile.verified(sample.data, source: sample.source)
            XCTAssertNil(decoded)
        }
    }

    func testEmbeddedImageDecodesOnlyFromMemory() async throws {
        let name = "data:image/png;base64," + HomeColorBlockImages.png(for: HomeMotionFixture.image)
            .base64EncodedString()
        let sample = try HomeMotionFixture(changes: [
            "assets": [["id": "icon", "w": 24, "h": 24, "u": "", "p": name, "e": 1]],
        ])
        let decoded = await HomeAnimationFile.verified(sample.data, source: sample.source)
        XCTAssertEqual(decoded?.images[name]?.width, 24)
    }

    func testReadyLateAndReducedMotionMakeOneChoicePerPresentation() async throws {
        let sample = try HomeMotionFixture()
        let popup = try await sample.popup()
        let store = HomePopupAnimations(cache: cache)
        let late = HomePopupArtwork(popup: popup, store: store, reducedMotion: false)
        XCTAssertNil(late.file)
        let task = store.prepare(sample.source) { _ in sample.response() }
        let duplicate = store.prepare(sample.source) { _ in XCTFail("不应重复下载")
            return nil
        }
        XCTAssertEqual(task, duplicate)
        await task?.value
        XCTAssertNil(late.file)
        let normal = HomePopupArtwork(popup: popup, store: store, reducedMotion: false)
        let reduced = HomePopupArtwork(popup: popup, store: store, reducedMotion: true)
        XCTAssertNotNil(normal.file)
        XCTAssertNil(reduced.file)
        XCTAssertNil(HomePopupArtwork.selection(nil, in: store, reducedMotion: false))
        XCTAssertNil(store.prepare(sample.source) { _ in XCTFail("内存中已有动效")
            return nil
        })
    }

    func testCorruptCacheIsRemovedAndNetworkBytesAlsoNeedVerification() async throws {
        let sample = try HomeMotionFixture()
        let other = try HomeMotionFixture(changes: ["op": 60])
        let request = URLRequest(url: sample.source.url)
        let store = HomePopupAnimations(cache: cache)
        cache.storeCachedResponse(other.response(), for: request)
        await store.prepare(sample.source) { _ in other.response() }?.value
        XCTAssertNil(store.ready(for: sample.source))
        XCTAssertNil(cache.cachedResponse(for: request))
        await store.prepare(sample.source) { _ in sample.response() }?.value
        XCTAssertNotNil(store.ready(for: sample.source))
        store.clear()
        XCTAssertNil(store.ready(for: sample.source))
        await store.prepare(sample.source) { _ in XCTFail("缓存内容通过二次校验，无需下载")
            return nil
        }?.value
        XCTAssertNotNil(store.ready(for: sample.source))
    }

    func testNoStoreAndClearWhilePreparing() async throws {
        let sample = try HomeMotionFixture()
        let store = HomePopupAnimations(cache: cache)
        let job = store.prepare(sample.source) { _ in sample.response() }
        store.clear()
        await job?.value
        XCTAssertNil(store.ready(for: sample.source))
        await store.prepare(sample.source) { _ in sample.response(policy: .notAllowed) }?.value
        XCTAssertNotNil(store.take(for: sample.source))
        XCTAssertNil(store.take(for: sample.source))
        XCTAssertNil(cache.cachedResponse(for: URLRequest(url: sample.source.url)))
    }

    func testCloseStopsAndDetachesImmediately() async throws {
        let sample = try HomeMotionFixture()
        let popup = try await sample.popup()
        let store = HomePopupAnimations(cache: cache)
        await store.prepare(sample.source) { _ in sample.response() }?.value
        let owner = HomePopupArtwork(popup: popup, store: store, reducedMotion: false)
        let player = try HomePopupMotionView.makePlayer(XCTUnwrap(owner.file))
        XCTAssertEqual(player.currentProgress, 0)
        XCTAssertEqual(player.loopMode, .playOnce)
        XCTAssertEqual(player.contentMode, .scaleAspectFit)
        XCTAssertTrue(player.accessibilityElementsHidden)
        XCTAssertFalse(player.isUserInteractionEnabled)
        owner.play(in: player)
        owner.stop()
        XCTAssertFalse(player.isAnimationPlaying)
        XCTAssertNil(player.animation)
        owner.play(in: player)
        XCTAssertFalse(player.isAnimationPlaying)
        HomePopupMotionView.dismantleUIView(player, coordinator: owner)
    }
}
