import Foundation
import ProductSearch
import XCTest

final class ProductPhotosTests: XCTestCase {
    func testPreservesOrderedUnionAddressesAndCapsAfterDeduplication() {
        let main = "https://img.example.test/m.png?src=%2B%3D&width=9"
        let rest = (0..<12).map { "https://img.example.test/\($0)" }
        let urls = [main, main, rest[0]] + rest
        let card: [String: Any] = ["image": main, "images": urls.map { ["url": $0] }]
        XCTAssertEqual(ProductPhotos.sources(card).map(\.absoluteString), [main] + rest.prefix(8))
    }

    func testMalformedIndividualImageDoesNotRemoveOtherPhotos() {
        let main = "https://img.example.test:443/m.png"
        let values: [Any] = [NSNull(), [:], ["url": "http://img.example.test/a"],
                             ["url": "https://u@img.example.test/a"], ["url": "https://img.example.test:8080/a"],
                             ["url": 5], ["url": main], ["url": "https://img.example.test/" + String(
                                 repeating: "a",
                                 count: 2048
                             )]]
        XCTAssertEqual(ProductPhotos.sources(["images": values]).map(\.absoluteString), [main])
    }

    func testSinglePhotoFallbackAndEmptyProduct() {
        let name = "https://img.example.test/1"
        XCTAssertEqual(ProductPhotos.sources(["image": name, "images": NSNull()]).first?.absoluteString, name)
        XCTAssertEqual(ProductPhotos.sources(["image": "", "images": []]), [])
        XCTAssertEqual(ProductPhotos.sources([:]), [])
    }
}
