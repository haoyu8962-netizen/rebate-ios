import Foundation
import Generated

/// 埋点队列的上报（03 §4.7；契约 POST /v1/events：受理才删，失败原样留着、沿用原 event_id 再报）。
public extension TrackerQueue {
    /// 上报到没有可报的或某批失败为止。未同意、强更检查没有结果、已有一批在途时不动。
    func flush() {
        guard settlePendingClear() else {
            return
        }
        while uploadNextBatch() {}
    }
}

extension TrackerQueue {
    private struct Batch {
        /// 队列里的原文（移除时按它找）。
        let stored: [String]
        let account: String?
    }

    /// 有一批正等服务端的结果。
    private var awaitingResult: Bool {
        if case .uploader = delivery {
            return !outstanding.isEmpty
        }
        return false
    }

    /// 报一批；返回要不要接着报下一批。
    private func uploadNextBatch() -> Bool {
        guard privacy == Self.consented, canUpload(), !events.isEmpty, !awaitingResult else {
            return false
        }
        let taken = generation
        guard let batch = nextBatch(), let packets = withDeviceId(batch.stored) else {
            return false
        }
        // 交出去之前再核对一次原始世代与发送守卫：取出之后撤回同意或切换环境的批次不提交。
        guard taken == generation, privacy == Self.consented, uploadGuard() else {
            return false
        }
        guard !packets.isEmpty else {
            return remove(batch) // 一条都解不开的坏数据：丢掉，不挡后面的
        }
        let ticket = TrackerUploadTicket(generation: taken, clientTicket: clientTicket(), account: batch.account)
        outstanding.append(ticket)
        switch delivery {
        case let .sink(sink):
            let accepted = sink(packets, ticket)
            // 票据生命周期（APP-03b 共性 26）：同步拒收的批次立即结束票据；已结束（含同步完成）的票据立即移除，
            // 只保留确实还在发送中的。否则定时重试每次失败都会留下一张票据，持续累积。
            if !accepted {
                ticket.finish()
            }
            outstanding.removeAll { !$0.isOutstanding }
            return accepted && remove(batch)
        case let .uploader(upload):
            upload(packets, ticket) { [weak self] accepted in
                self?.settle(batch, ticket, accepted: accepted)
            }
            return false
        }
    }

    /// 一批的结果回来了。已作废（撤回同意、切换环境）或重复回报的不写回。
    private func settle(_ batch: Batch, _ ticket: TrackerUploadTicket, accepted: Bool) {
        guard outstanding.contains(where: { $0 === ticket }) else {
            return
        }
        ticket.finish()
        outstanding.removeAll { $0 === ticket }
        if accepted, remove(batch) {
            flush()
        }
    }

    /// 先写文件再改内存；写不进去就留着，下次重发由服务端去重。
    private func remove(_ batch: Batch) -> Bool {
        let sent = Set(batch.stored)
        let remaining = events.filter { !sent.contains($0) }
        guard persist(remaining) else {
            return false
        }
        events = remaining
        return true
    }

    /// 此刻能报的最早一条，连同它同一账号的，最多 10 条。游客事件随时可报；登录账号的只在此刻登录的就是它时才报。
    private func nextBatch() -> Batch? {
        let current = userId().flatMap { $0.isEmpty ? nil : $0 }
        var owner: String??
        var stored: [String] = []
        for packet in events where stored.count < Self.batchSize {
            let account = Self.account(of: packet)
            if let owner {
                guard account == owner else { continue }
            } else {
                guard account == nil || account == current else { continue }
                owner = .some(account)
            }
            stored.append(packet)
        }
        return owner.map { Batch(stored: stored, account: $0) }
    }

    /// 还能再放一条的队列；满了就去掉别的账号最旧的一条，没有可去的返回 nil。游客和当前账号的随时能报，不去。
    func roomForOne() -> [String]? {
        guard events.count >= Self.capacity else {
            return events
        }
        let current = userId().flatMap { $0.isEmpty ? nil : $0 }
        guard let stale = events.firstIndex(where: {
            let account = Self.account(of: $0)
            return account != nil && account != current
        }) else {
            return nil
        }
        var kept = events
        kept.remove(at: stale)
        return kept
    }

    private static func account(of packet: String) -> String? {
        (ConfigDocument.parse(packet)?.object["user_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 没有 device_id 的事件补上当前的；当前也没有时返回 nil（先不上报）。
    private func withDeviceId(_ batch: [String]) -> [String]? {
        var result: [String] = []
        for packet in batch {
            guard var object = ConfigDocument.parse(packet)?.object else {
                continue
            }
            if (object["device_id"] as? String)?.isEmpty ?? true {
                guard let device = currentDeviceId(), !device.isEmpty else {
                    return nil
                }
                object["device_id"] = device
                result.append(ConfigDocument.encode(object) ?? packet)
            } else {
                result.append(packet)
            }
        }
        return result
    }
}
