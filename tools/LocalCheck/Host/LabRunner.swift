import Foundation

@MainActor
enum LabRunner {
    static func run(_ page: LabPage) async -> [LabRecord] {
        guard !Task.isCancelled else { return [] }
        switch page {
        case .share: return await LabShare.run()
        case .paste: return await PasteSample.run()
        case .callback: return CallbackSample.allCases.map { $0.run() }
        case .jump:
            var results: [LabRecord] = []
            for item in JumpSample.allCases {
                guard !Task.isCancelled else { return [] }
                await results.append(item.run())
            }
            return Task.isCancelled ? [] : results
        }
    }

    static func destination(_ url: URL) -> LabPage? {
        LabPage.allCases.first { url.absoluteString == "couli-local-sample://demo/" + $0.rawValue }
    }
}
