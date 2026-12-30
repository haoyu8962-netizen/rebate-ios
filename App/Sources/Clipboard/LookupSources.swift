import Clipboard
import Foundation

/// 输入原文只保存在 RebateLookup。选区和 UIKit 同用 UTF-16 坐标，空行、CRLF、表情及前后空白不参与截断。
struct LookupSource: Equatable {
    let number: Int
    let range: NSRange
    let titleScope: NSRange?
    var rejection: LookupRejection?
    var disabledPlatform: String? {
        rejection?.platform
    }

    func title(in input: String) -> String? {
        guard let titleScope, let span = Range(titleScope, in: input) else { return nil }
        return ClipboardText.singleQuotedName(String(input[span]))
    }
}

struct LookupIssue {
    let id: String
    let revision: Int
    let source: LookupSource?
    let platform: String?
    var cardTitle: String?
    var productKey: String?
}

/// 定位信息在原分类器选完链接后单独生成，不改变准入、去重或上传内容。
struct LookupSources {
    private(set) var links: [LookupSource] = []
    private(set) var local: [LookupSource] = []

    init() {}

    init(_ input: String, accepted: [String], domains: [String], disabled: [String: LookupRejection] = [:]) {
        let eligible = Set(accepted)
        let original = input as NSString
        var seen: Set<String> = []
        var number = 0
        for item in Self.entries(in: input) {
            let value = original.substring(with: item.range)
            if item.isLink {
                guard eligible.contains(value) else { continue }
                number += 1
                guard seen.insert(value).inserted else { continue }
                if let rejection = disabled[value] {
                    local.append(LookupSource(number: number, range: item.range, titleScope: nil,
                                              rejection: rejection))
                } else {
                    links.append(LookupSource(number: number, range: item.range, titleScope: item.titleScope))
                }
            } else {
                guard !ClipboardClassifier.inviteTriggered(value, shareDomains: domains),
                      eligible.isEmpty || ClipboardText.quotedTitle(value) == nil else { continue }
                number += 1
                local.append(LookupSource(number: number, range: item.range, titleScope: nil))
            }
        }
        // 一件商品可把「标题」放在单独一行。多件商品不跨行猜测。
        if let item = links.first, accepted.count == 1, local.isEmpty,
           ClipboardText.singleCandidateName(input) != nil,
           !ClipboardClassifier.inviteTriggered(input, shareDomains: domains) {
            links[0] = LookupSource(
                number: item.number,
                range: item.range,
                titleScope: NSRange(input.startIndex..., in: input)
            )
        }
    }

    private struct Entry {
        let range: NSRange
        let isLink: Bool
        var titleScope: NSRange?
    }

    /// 标题里的中文标点不分隔商品，例如「鲜奶，250 毫升」。
    private static func parts(_ input: String) -> [Substring] {
        var quoted = false
        return input.split { character in
            if character.isNewline {
                quoted = false
                return true
            }
            if character == "「" {
                quoted = true
            }
            if character == "」" {
                quoted = false
            }
            return !quoted && "，、；。".contains(character)
        }
    }

    /// 中文分隔符和换行不会出现在分类器的 URL 内。不同商品之间的横向空白也可分隔独立错误项。
    private static func entries(in input: String) -> [Entry] {
        let original = input as NSString
        var offset = 0
        var result = [Entry]()
        for part in parts(input) {
            let word = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            let scope = original.range(of: word, options: .literal,
                                       range: NSRange(location: offset, length: original.length - offset))
            guard scope.location != NSNotFound else { continue }
            offset = NSMaxRange(scope)
            let ranges = ClipboardText.productCandidates(word).map { item in
                NSRange(location: scope.location + item.range.location, length: item.range.length)
            }
            guard let first = ranges.first else {
                result.append(Entry(range: scope, isLink: false))
                continue
            }
            let boundaries = [scope.location] + ranges.map(NSMaxRange)
            let ends = ranges.map(\.location) + [NSMaxRange(scope)]
            let gaps = zip(boundaries, ends).map { NSRange(location: $0, length: $1 - $0) }
            let titles = gaps.map { gap in
                let value = original.substring(with: gap)
                return ClipboardText.singleQuotedName(value) != nil && !ClipboardText.containsReference(value)
            }
            // 同行若有多件，只有「标题在前」或「标题在后」的关系能逐件对齐才预填。
            let prefix = titles.dropLast().allSatisfy(\.self) && titles.last == false
            let suffix = titles.dropFirst().allSatisfy(\.self) && titles.first == false
            for (index, span) in ranges.enumerated() {
                if span != first, let extra = unmatched(gaps[index], in: original) {
                    result.append(Entry(range: extra, isLink: false))
                }
                let title = prefix ? gaps[index] : (suffix ? gaps[index + 1] : nil)
                result.append(Entry(range: span, isLink: true, titleScope: title))
            }
        }
        return result
    }

    private static func unmatched(_ gap: NSRange, in original: NSString) -> NSRange? {
        let word = original.substring(with: gap).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !word.allSatisfy({ ",;".contains($0) }), !word.contains("「"), !word.contains("」"),
              !word.contains("【") else { return nil }
        let selection = original.range(of: word, options: .literal, range: gap)
        return selection.location == NSNotFound ? nil : selection
    }

    /// hit.raw 可以是完整链接或包含该链接的文案。不可定位时不猜第几条，也不挪用其他商品的标题。
    func source(for hit: ParseRow?, in input: String) -> LookupSource? {
        guard let raw = hit?.hitRaw, !raw.isEmpty else {
            if links.count == 1 {
                return links.first
            }
            return links.isEmpty && local.count == 1 ? local.first : nil
        }
        let matches = ClipboardText.productCandidates(raw).map(\.value)
        guard matches.count == 1, let url = matches.first else { return nil }
        return links.first { item in
            guard let span = Range(item.range, in: input) else { return false }
            return input[span] == url
        }
    }
}

extension RebateLookup {
    var localIssues: [LookupIssue] {
        if sources.links.isEmpty, sources.local.count == 1 {
            return []
        }
        return sources.local.map { source in
            LookupIssue(
                id: "local.\(source.number)",
                revision: revision,
                source: source,
                platform: source.disabledPlatform
            )
        }
    }

    var singleIssue: LookupIssue? {
        guard searchByName, sources.local.isEmpty || !sources.links.isEmpty || sources.local.count == 1
        else { return nil }
        return issue(for: failedHit, id: "single")
    }

    func issue(for hit: ParseRow?, id: String) -> LookupIssue {
        let ambiguous = rows.count > 1 && (hit?.hitRaw ?? "").isEmpty
        let source = ambiguous ? nil : sources.source(for: hit, in: input)
        return LookupIssue(id: id, revision: revision, source: source,
                           platform: hit?.hitPlatform ?? (hit?.card?["platform"] as? String) ?? source?
                               .disabledPlatform,
                           cardTitle: hit?.card?["title"] as? String, productKey: hit?.card?["product_key"] as? String)
    }
}
