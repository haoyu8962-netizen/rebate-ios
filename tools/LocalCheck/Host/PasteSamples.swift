import Clipboard
import UIKit

/// 文本是编译进工具的合成数据。只探测临时专用板的模式，分类器直接使用原始样例。
struct PasteSample {
    static let patterns = ["probableWebURL", "probableWebSearch", "links"]
    static let groups = ["tb_short", "tb_token", "jd", "pdd", "invite"]
    static let all = groups.flatMap { group in (1...5).map { PasteSample(group: group, number: $0) } }

    let group: String
    let number: Int
    var id: String {
        "paste.\(group).\(number)"
    }

    private static let domain = "sample.example.invalid"

    var text: String {
        let short = "https://e.tb.cn/h.Sample0\(number)"
        switch group {
        case "tb_short": return short
        case "tb_token":
            let sample = "￥SampleTB0\(number)￥"
            return number.isMultiple(of: 2) ? sample + " " + short : sample
        case "jd": return "https://u.jd.com/local-sample-\(number)"
        case "pdd": return "https://mobile.yangkeduo.com/goods.html?goods_id=Sample\(number)"
        default:
            let code = "K7M2Q" + String(2 + number)
            return number.isMultiple(of: 2)
                ? "https://" + Self.domain + "/i/" + code
                : LabText.format("paste.invite.example", code)
        }
    }

    private var kind: String {
        let context = ClipboardContext(
            selfWritten: [], prompted: [], inviteEligible: true, selfInviteCode: nil, shareDomains: [Self.domain]
        )
        return ClipboardClassifier.classify(text: text, context: context, rules: .defaults, nowMs: 0).kindRaw
    }

    /// 模式命中随系统而异，未返回时不能伪装成全未命中。
    func record(_ matches: [String: String]?) -> LabRecord {
        var fields = matches ?? [:]
        let classification = kind
        fields["text"] = text
        fields["classification"] = classification
        let pass = matches != nil && classification == (group == "invite" ? "invite" : "product")
        return LabRecord(id: id, page: .paste, group: group, passed: pass, details: fields)
    }

    func accepts(_ candidate: LabRecord) -> Bool {
        var matches: [String: String] = [:]
        for key in Self.patterns {
            guard let raw = candidate.details[key], raw == "true" || raw == "false" else {
                return candidate == record(nil)
            }
            matches[key] = raw
        }
        return candidate == record(matches)
    }

    @MainActor static func run() async -> [LabRecord] {
        await run(session: .shared) { board in await LocalPasteProbe().observe(board) }
    }

    @MainActor static func run(
        session: PasteBoardSession, detect: @escaping Detection
    ) async -> [LabRecord] {
        await run { LocalBatchBoard(session: session, detect: detect) }
    }

    @MainActor static func run(makeBoard: () -> any PasteBatchBoard) async -> [LabRecord] {
        guard !Task.isCancelled else { return [] }
        let board = makeBoard()
        defer { board.remove() }
        var results: [LabRecord] = []
        for item in all {
            guard !Task.isCancelled else { return [] }
            let matches = await board.observe(item)
            guard !Task.isCancelled else { return [] }
            results.append(item.record(matches))
        }
        guard board.valid else { return all.map { $0.record(nil) } }
        return results
    }

    typealias Detection = @MainActor (UIPasteboard) async -> [[String: String]]?
}

/// 一轮只调用一次系统检测。缺项、输入已更改或检测已失效时整轮标为不可用。
@MainActor
private final class LocalBatchBoard: PasteBatchBoard {
    private let session: PasteBoardSession
    private let detect: PasteSample.Detection
    private var board: UIPasteboard?
    private var observed: [String: [String: String]]?

    init(session: PasteBoardSession, detect: @escaping PasteSample.Detection) {
        self.session = session
        self.detect = detect
        board = session.acquire()
    }

    var valid: Bool {
        guard let board, observed?.count == PasteSample.all.count else { return false }
        return session.isCurrent(board)
    }

    func observe(_ sample: PasteSample) async -> [String: String]? {
        guard !Task.isCancelled, let board else { return nil }
        if let observed {
            return observed[sample.id]
        }
        observed = [:]
        let samples = PasteSample.all
        guard session.isCurrent(board),
              let results = await detect(board), !Task.isCancelled,
              session.isCurrent(board), results.count == samples.count,
              results.allSatisfy(Self.isComplete) else { return nil }
        observed = Dictionary(uniqueKeysWithValues: zip(samples.map(\.id), results))
        return observed?[sample.id]
    }

    private nonisolated static func isComplete(_ fields: [String: String]) -> Bool {
        fields.count == PasteSample.patterns.count && PasteSample.patterns.allSatisfy {
            fields[$0] == "true" || fields[$0] == "false"
        }
    }

    func remove() {
        guard let board else { return }
        let cancelled = Task.isCancelled || !valid
        self.board = nil
        session.release(board, cancelled: cancelled)
    }
}

@MainActor
private final class LocalPasteProbe {
    private var waiting: CheckedContinuation<[[String: String]]?, Never>?
    private var timeout: Task<Void, Never>?

    func observe(_ board: UIPasteboard) async -> [[String: String]]? {
        guard !Task.isCancelled else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting = continuation
                guard !Task.isCancelled else {
                    finish(nil)
                    return
                }
                timeout = Task {
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled {
                        finish(nil)
                    }
                }
                let patterns: Set<PartialKeyPath<UIPasteboard.DetectedValues>> = [
                    \.probableWebURL, \.probableWebSearch, \.links,
                ]
                board.detectPatterns(for: patterns, inItemSet: nil) { @Sendable result in
                    let matches = (try? result.get())?.map { hits in
                        [
                            "probableWebURL": String(hits.contains(\.probableWebURL)),
                            "probableWebSearch": String(hits.contains(\.probableWebSearch)),
                            "links": String(hits.contains(\.links)),
                        ]
                    }
                    Task { @MainActor in self.finish(matches) }
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(nil) }
        }
    }

    private func finish(_ value: [[String: String]]?) {
        guard let waiting else { return }
        self.waiting = nil
        timeout?.cancel()
        timeout = nil
        waiting.resume(returning: value)
    }
}

@MainActor
protocol PasteBatchBoard: AnyObject {
    var valid: Bool { get }
    func observe(_ sample: PasteSample) async -> [String: String]?
    func remove()
}

extension PasteBatchBoard {
    var valid: Bool {
        true
    }
}
