import Foundation
import Generated

/// 埋点事件构造函数：events.yaml 的生成物（`Generated.TrackerEvents`），业务代码只能调用这里的函数（TECH-21）。
public typealias ClientEvents = TrackerEvents

/// 埋点队列（03 §4.7）：采集、持久化、批量上报。
///
/// - 只在隐私「已同意」时采集与上报；未同意、基本模式不采集、不上报（BR-ID-11）。隐私离开「已同意」（撤回同意）时
///   立即清空队列（先清内存再写文件；写失败时下次创建队列、以及之后每次隐私变化都再清一次），之后再同意也不会复活。
///   创建队列时隐私不是「已同意」也先清掉文件里的旧事件。
/// - 公共字段：event_id、name、client_at（ISO 8601 带时区）、session_id、device_id、user_id（游客为空，采集时定下，
///   登录后不回写）、platform、app_version、channel、page、spm、trace_id；事件自身字段与公共字段同级。
/// - device_id 采集时还没有（设备尚未注册）的，上报前补上当前的；仍没有就先不上报。
/// - 队列持久化（离线可恢复），上限 500 条：满了先腾掉别的账号最旧的一条（它们要等那个账号再登录才报得出去，不能
///   一直占着），没有可腾的就拒收新事件（TODO(N-21): 溢出丢旧还是丢新未规定，这里丢新）。
/// - 每满 10 条触发一次上报（另由 `TrackerUploadTimer` 每 10 秒触发）；每批最多 10 条，被受理才从队列移除
///   （先写文件再改内存；写文件失败时保留在队列，下次重发，服务端按 event_id 去重）。失败即停，等下一次触发。
/// - 按账号分批（`TrackerQueue+Upload.swift`）：服务端只按令牌认人，一批只放同一个 user_id 的事件；别的账号的留着等它再登录。
/// - 强更检查没有结果（检查中、未知）时只入队不上报（`canUpload` 为 false）。
/// - 上报经可注入的 `uploader`（生产：联网，结果稍后回来；同一时刻只报一批）或 `sink`（同步给出结果）。清理世代变化时作废并取消
///   已交接批次的票据，迟到的结果不写回。
///
/// 不是线程安全的：生产代码只在主线程使用（App 的 AppTracker 是 @MainActor）。
public final class TrackerQueue {
    public static let capacity = 500
    public static let batchSize = 10
    public static let consented = "consented"

    /// 一批事件怎么交出去。
    enum Delivery {
        /// 同步给出结果：true 即移出队列（票据可以晚些结束）。
        case sink(([String], TrackerUploadTicket) -> Bool)
        /// 结果稍后在主线程回来：true = 服务端已受理，这时才移出队列。
        case uploader(Uploader)
    }

    public typealias Uploader = (
        _ events: [String], _ ticket: TrackerUploadTicket, _ done: @escaping (_ accepted: Bool) -> Void
    ) -> Void

    private let readFile: () throws -> String?
    private let writeFile: (String?) throws -> Void
    let delivery: Delivery
    let clientTicket: () -> UInt64?
    /// 已交给 sink、还没结束的批次票据：清理世代变化时全部作废并取消。
    var outstanding: [TrackerUploadTicket] = []
    let userId: () -> String?
    let currentDeviceId: () -> String?
    private let platform: String
    private let appVersion: String
    private let channel: String?
    private let sessionId: String
    private let clock: () -> Int64
    let canUpload: () -> Bool
    private let newEventId: () -> String

    var privacy: String
    var events: [String] = []
    /// 清队列时删文件失败：之后再试；确认清空前不加载、不采集、不上报旧队列。
    private var clearPending = false
    /// 持久化的「待清理」标记（读：是否在；写：置上 / 去掉）。删文件失败时置上，下次创建队列先清理再说。
    private let readClearMarker: () -> Bool
    private let writeClearMarker: (Bool) throws -> Void
    /// 交给 sink 之前的外部发送守卫（App：隐私已同意、凭据可读、环境就绪；撤回与切换环境共用）。
    let uploadGuard: () -> Bool
    /// 清理世代：清队列、隐私变化时 +1。取出的批次交给 sink 前再核对，撤回后不提交（APP-03b 共性 16）。
    var generation: UInt64 = 0

    /// 生产入口：device_id 每次取当前值（设备注册后才有）。
    public init(
        readFile: @escaping () throws -> String?,
        writeFile: @escaping (String?) throws -> Void,
        sink: @escaping ([String]) -> Bool,
        privacy: String,
        userId: @escaping () -> String?,
        currentDeviceId: @escaping () -> String?,
        platform: String,
        appVersion: String,
        channel: String?,
        sessionId: String,
        clock: @escaping () -> Int64,
        canUpload: @escaping () -> Bool,
        newEventId: @escaping () -> String = { UUID().uuidString.lowercased() },
        readClearMarker: @escaping () -> Bool = { false },
        writeClearMarker: @escaping (Bool) throws -> Void = { _ in },
        uploadGuard: @escaping () -> Bool = { true },
        ticketedSink: (([String], TrackerUploadTicket) -> Bool)? = nil,
        uploader: Uploader? = nil,
        clientTicket: @escaping () -> UInt64? = { nil }
    ) {
        self.readFile = readFile
        self.writeFile = writeFile
        // 只收批次的 sink：同步返回即结束，票据随即释放。
        delivery = uploader.map(Delivery.uploader) ?? .sink(ticketedSink ?? { batch, ticket in
            defer { ticket.finish() }
            return sink(batch)
        })
        self.clientTicket = clientTicket
        self.privacy = privacy
        self.userId = userId
        self.currentDeviceId = currentDeviceId
        self.platform = platform
        self.appVersion = appVersion
        self.channel = channel
        self.sessionId = sessionId
        self.clock = clock
        self.canUpload = canUpload
        self.newEventId = newEventId
        self.readClearMarker = readClearMarker
        self.writeClearMarker = writeClearMarker
        self.uploadGuard = uploadGuard
        clearPending = readClearMarker()
        if privacy == Self.consented, !clearPending {
            events = (try? readFile()).flatMap(Self.decode) ?? []
        } else {
            // 未同意，或上次清理没完成（持久化标记在）：先清；清不掉就不加载旧队列。
            clearQueue()
        }
    }

    /// 固定 device_id（向量测试的接线形状）。
    public convenience init(
        readFile: @escaping () throws -> String?,
        writeFile: @escaping (String?) throws -> Void,
        sink: @escaping ([String]) -> Bool,
        privacy: String,
        userId: @escaping () -> String?,
        deviceId: String?,
        platform: String,
        appVersion: String,
        sessionId: String,
        clock: @escaping () -> Int64,
        canUpload: @escaping () -> Bool
    ) {
        self.init(
            readFile: readFile, writeFile: writeFile, sink: sink, privacy: privacy, userId: userId,
            currentDeviceId: { deviceId }, platform: platform, appVersion: appVersion, channel: nil,
            sessionId: sessionId, clock: clock, canUpload: canUpload
        )
    }

    /// 队列里的事件数。
    public var queueSize: Int {
        events.count
    }

    /// 已交给 sink、仍在发送中的批次票据数（诊断与测试）。
    public var outstandingTickets: Int {
        outstanding.count
    }

    /// 采集一条事件；返回是否接受（未同意、基本模式、队列已满、条件必填字段缺失时不接受）。
    @discardableResult
    public func track(event: TrackEvent) -> Bool {
        track(event: event, attribution: nil)
    }

    /// 采集一条带固定账号归属的事件（APP-08 iOS r3g NEW-06）：`attribution` 给出时 user_id 取它，不读当前会话；nil 同 `track(event:)`。
    @discardableResult
    public func track(event: TrackEvent, attribution: TrackAttribution?) -> Bool {
        guard settlePendingClear(), privacy == Self.consented, event.missingRequired.isEmpty,
              let kept = roomForOne(),
              let packet = encode(event, attribution: attribution)
        else {
            return false
        }
        let next = kept + [packet]
        guard persist(next) else {
            return false
        }
        events = next
        if events.count.isMultiple(of: Self.batchSize) {
            flush()
        }
        return true
    }

    /// 隐私状态变化（consented / not_decided / basic_mode）：离开「已同意」立即清空队列。
    public func onPrivacyChanged(state: String) {
        if state != privacy {
            advanceGeneration()
        }
        privacy = state
        if state != Self.consented || clearPending {
            clearQueue()
        }
    }

    /// 撤回同意、切换环境的清理：清空队列与文件。删文件失败抛错（内存已清，持久化的待清理标记置上，之后重试）。
    public func clearForCleanup() throws {
        events = []
        advanceGeneration()
        do {
            try writeFile(nil)
        } catch {
            markClearPending()
            throw error
        }
        clearPending = false
        try? writeClearMarker(false)
    }

    // MARK: - 内部

    /// 清理世代 +1，并作废、取消已交给 sink 的批次（交接之后撤回同意或切换环境的发送不再继续）。
    private func advanceGeneration() {
        generation &+= 1
        let tickets = outstanding
        outstanding.removeAll()
        tickets.forEach { $0.cancel() }
    }

    private func clearQueue() {
        try? clearForCleanup()
    }

    private func markClearPending() {
        clearPending = true
        try? writeClearMarker(true)
    }

    /// 有未完成的清理时先重试；仍清不掉返回 false（不采集、不上报）。
    func settlePendingClear() -> Bool {
        if clearPending || readClearMarker() {
            clearQueue()
        }
        return !clearPending
    }

    func persist(_ next: [String]) -> Bool {
        let text = next.isEmpty ? nil : Self.encodeFile(next)
        guard next.isEmpty || text != nil else {
            return false
        }
        return (try? writeFile(text)) != nil
    }

    private func encode(_ event: TrackEvent, attribution: TrackAttribution?) -> String? {
        var object: [String: Any] = [:]
        for (key, value) in event.fields {
            switch value {
            case let .string(text): object[key] = text
            case let .integer(number): object[key] = number
            case let .boolean(flag): object[key] = flag
            }
        }
        object["event_id"] = newEventId()
        object["name"] = event.name
        object["client_at"] = Self.timestamp(clock())
        object["session_id"] = sessionId
        if let device = currentDeviceId(), !device.isEmpty {
            object["device_id"] = device
        }
        // 带固定归属的事件只用发起时的账号（r3g NEW-06），不读当前会话
        let user = attribution.map(\.userId) ?? userId()
        if let user, !user.isEmpty {
            object["user_id"] = user
        }
        object["platform"] = platform
        object["app_version"] = appVersion
        if let channel, !channel.isEmpty {
            object["channel"] = channel
        }
        object["page"] = event.page
        if let spm = event.spm {
            object["spm"] = spm
        }
        if let trace = event.traceId {
            object["trace_id"] = trace
        }
        return ConfigDocument.encode(object)
    }
}

extension TrackerQueue {
    static func timestamp(_ millis: Int64) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone.current
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
    }

    fileprivate static func encodeFile(_ events: [String]) -> String? {
        ConfigDocument.encode(["v": 1, "events": events])
    }

    fileprivate static func decode(_ text: String?) -> [String]? {
        guard let root = ConfigDocument.parse(text), root.object["v"] as? Int == 1,
              let events = root.object["events"] as? [String]
        else {
            return nil
        }
        return Array(events.prefix(capacity))
    }
}
