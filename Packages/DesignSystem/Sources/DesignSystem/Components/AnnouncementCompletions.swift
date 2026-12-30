import Combine
import UIKit

/// 一页内的错误共用登记。系统只返回文字和成功标记，无法据此辨别同一句话的先后轮次。
/// 页面持续接收完成通知，即使错误组件正被加载态替换，也要结清前一次播报。
@MainActor
public final class AnnouncementCompletions {
    public struct Outcome {
        public let text: String
        public let completed: Bool
    }

    private struct Group {
        var remaining = 0
        var interrupted = false
    }

    private var groups: [String: Group] = [:]
    let outcomes = PassthroughSubject<Outcome, Never>()

    public init() {}

    public func begin(_ text: String) {
        // 保留未收到的同文回执数，防止提前移焦。主动重试开启新的等待，不能继承前次的中断。
        let pending = groups[text]?.remaining ?? 0
        groups[text] = Group(remaining: pending + 1)
    }

    /// 同一句要等全部成功。明确中断时立即撤掉本轮等待，不能等兜底计时器再次抢焦点。
    public func receive(_ note: Notification) -> Outcome? {
        guard let text = note.userInfo?[UIAccessibility.announcementStringValueUserInfoKey] as? String,
              var group = groups[text] else { return nil }
        group.remaining -= 1
        if note.userInfo?[UIAccessibility.announcementWasSuccessfulUserInfoKey] as? Bool != true {
            group.interrupted = true
        }
        groups[text] = group.remaining > 0 ? group : nil
        guard group.remaining == 0 || group.interrupted else { return nil }
        let outcome = Outcome(text: text, completed: !group.interrupted)
        outcomes.send(outcome)
        return outcome
    }
}
