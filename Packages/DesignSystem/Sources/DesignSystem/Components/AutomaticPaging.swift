import SwiftUI

/// D37：原生端使用系统转场。页面切到后台就暂停计时，读屏或减弱动态时只保留手动切换。
public struct CouliMotion: DynamicProperty {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    public init() {}

    public func pages<ID: Hashable & Sendable>(_ ids: [ID], selection: ID, intervalMillis: Int64,
                                               enabled: Bool = true) -> CouliPageCycle<ID> {
        CouliPageCycle(ids: ids, selection: selection, intervalMillis: intervalMillis,
                       policy: PagingPolicy(enabled: enabled, active: phase == .active,
                                            reduced: reduceMotion, voiceOver: voiceOver))
    }
}

struct PagingPolicy: Equatable, Sendable {
    let enabled: Bool
    let active: Bool
    let reduced: Bool
    let voiceOver: Bool

    var allowsRotation: Bool {
        enabled && !reduced && !voiceOver
    }
}

/// 每次任务只换一页。手动翻页、到期撤项、周期改变或离开前台都会取消上一轮计时。
public struct CouliPageCycle<ID: Hashable & Sendable>: Equatable, Sendable {
    let ids: [ID]
    let selection: ID
    let intervalMillis: Int64
    let policy: PagingPolicy

    public var current: ID {
        ids.contains(selection) ? selection : ids.first ?? selection
    }

    /// 公告不能手动翻页，禁用自动切换时完整展示。暂时失焦不改变布局。
    public var showsAll: Bool {
        !policy.allowsRotation || intervalMillis <= 0 || ids.count < 2
    }

    var next: ID? {
        guard !showsAll, policy.active, let index = ids.firstIndex(of: current) else { return nil }
        return ids[(index + 1) % ids.count]
    }

    @MainActor
    func advance(_ binding: Binding<ID>, wait: @MainActor (Duration) async throws -> Void) async {
        guard !Task.isCancelled, binding.wrappedValue == selection else { return }
        if current != selection {
            binding.wrappedValue = current
            return
        }
        guard let next else { return }
        do {
            // 沿用搜索运营位的 1 秒下限，异常配置不能让画面高速闪动。
            try await wait(.milliseconds(max(1000, intervalMillis)))
        } catch { return }
        guard !Task.isCancelled, binding.wrappedValue == selection else { return }
        withAnimation { binding.wrappedValue = next }
    }
}

public extension View {
    func couliAutoAdvance<ID>(_ cycle: CouliPageCycle<ID>, selection: Binding<ID>) -> some View {
        task(id: cycle) {
            await cycle.advance(selection) { try await Task.sleep(for: $0) }
        }
    }
}
