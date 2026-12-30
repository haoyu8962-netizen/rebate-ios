import Clipboard
import Router

extension AppClipboard {
    /// 点击时的票据。
    struct PasteTicket {
        let id: Int64
        let entry: String
        /// 自动识别出的商品提示条里点的（读到正文后按 hash 排除 App 自写）；首页常驻卡、SearchTyping 的手动粘贴为 false。
        let autoTask: Bool
        let origin: String
        let screen: Int64
        let manual: Int64
        let round: Int64
        let session: UInt64
        let epoch: UInt64
        let lookupRevision: Int?
    }

    /// 输入框只保存这次点击的归属。手工在系统输入框粘贴链接时也需要同样的归属，不发起读取。
    func pasteTicket(entry: String, autoTask: Bool = false) -> PasteTicket {
        PasteTicket(
            id: counter, entry: entry, autoTask: autoTask, origin: currentOrigin(), screen: screenGen,
            manual: manualGen, round: watcher.round, session: deps.sessionGeneration(), epoch: deps.networkEpoch(),
            lookupRevision: lookup?.revision
        )
    }

    /// 系统交付和用户确认是两个时刻，必须分别核对同一张票据。
    func ownsPaste(_ ticket: PasteTicket) -> Bool {
        ticket.round == watcher.round && ticket.screen == screenGen && ticket.manual == manualGen
            && currentOrigin() == ticket.origin && overlayClear() && ticket.lookupRevision == lookup?.revision
            && deps.privacy() == .consented && deps.sessionGeneration() == ticket.session
            && deps.networkEpoch() == ticket.epoch
    }
}
