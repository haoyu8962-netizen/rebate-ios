import Foundation

enum LabPage: String, Identifiable, Codable, CaseIterable, Sendable {
    case share
    case paste
    case jump
    case callback

    var id: String {
        rawValue
    }

    var title: String {
        LabText.string("page." + rawValue)
    }

    var icon: String {
        switch self {
        case .share: "square.and.arrow.up"
        case .paste: "doc.on.clipboard"
        case .jump: "arrow.triangle.branch"
        case .callback: "link"
        }
    }
}

struct LabRecord: Identifiable, Sendable, Codable, Equatable {
    let id: String
    let page: LabPage
    let group: String
    let passed: Bool
    let details: [String: String]
}
