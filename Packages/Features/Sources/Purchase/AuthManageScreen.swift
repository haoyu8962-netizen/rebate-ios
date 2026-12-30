import Combine
import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 授权管理页配置（App 组合：执行器、文案、出口）。
@MainActor
public final class AuthManagePageConfig: ObservableObject {
    public let controller: AuthManageController
    public let texts: SearchTexts
    public var onBack: () -> Void = {}
    /// 【联系客服】（统一客服出口未接入前经 Router 打开帮助中心，TODO(N-28) A03 同口径）。
    public var onContact: () -> Void = {}
    private var started = false

    public init(controller: AuthManageController, texts: SearchTexts) {
        self.controller = controller
        self.texts = texts
    }

    /// 页面第一次出现时加载（被盖住再回来不重新加载；授权回来由执行器刷新）。进入页面不自动发起授权（共性第 14 条）。
    func start() {
        guard !started else { return }
        started = true
        controller.load()
    }
}

/// 只呈现当前执行器提供的状态。返回时由系统导航栈出栈；不复制平台绑定数据、不从外跳推断授权成功。
public struct AuthManageScreen: View {
    private let config: AuthManagePageConfig
    @ObservedObject private var controller: AuthManageController
    @Environment(\.scenePhase) private var scene
    @State private var visible = false
    @State private var toast: CouliToastMessage?
    @State private var lastUpdate: Int64?

    public init(config: AuthManagePageConfig) {
        self.config = config
        controller = config.controller
    }

    private var text: PurchaseText {
        PurchaseText(texts: config.texts)
    }

    public var body: some View {
        let state = controller.state
        VStack(spacing: 0) {
            if let toast, visible, scene == .active, !controller.revoked {
                // 在内容上方留足消息本身的高度，大字模式也不覆盖首个平台或操作。
                Toast(toast.text, icon: toast.icon)
                    .padding(.horizontal, CouliSpacing.s4)
                    .padding(.top, CouliSpacing.s2)
                    .accessibilityIdentifier("authManage.notice")
                    .task(id: toast.id) {
                        CouliStatusAnnouncer.polite(toast.text)
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        if !Task.isCancelled, self.toast?.id == toast.id {
                            self.toast = nil
                        }
                    }
            }
            if state.rows.isEmpty {
                firstLoad(state)
            } else {
                platforms(state)
            }
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .navigationTitle(Text(verbatim: text.text(PurchaseKeys.manageTitle)))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onAppear {
            visible = true
            if scene == .active {
                presentNotice(state.toast)
            }
        }
        .task { config.start() }
        .onDisappear {
            visible = false
            toast = nil
        }
        .onChange(of: scene) { phase in
            if phase != .active {
                toast = nil
            }
        }
        .onChange(of: state.phase) { phase in
            if phase == .content {
                lastUpdate = Self.now
            }
        }
        // 场景回到前台和结果到达的顺序不固定。用两者的最新组合，避免在回调里读到上一次的场景。
        .onChange(of: scene == .active ? state.toast : nil) { presentNotice($0) }
    }

    private func presentNotice(_ value: PurchaseToast?) {
        guard visible, controller.canPresentResult,
              let value, controller.state.toast == value else { return }
        toast = CouliToastMessage(resultMessage(value), icon: .warning)
        controller.consumeToast()
    }

    @ViewBuilder
    private func firstLoad(_ state: AuthManageState) -> some View {
        if state.phase == .error {
            ScrollView {
                if controller.revoked {
                    EmptyState(icon: .alert, title: text.text("state.load_failed.title"),
                               actionTitle: text.text(PurchaseKeys.back), action: config.onBack)
                } else {
                    let offline = state.errorKey == AuthManageController.networkKey
                    ErrorState(
                        title: text.text(offline ? "net.unavailable" : "state.load_failed.title"),
                        message: failureMessage(state),
                        retryTitle: text.text("state.retry"), retry: reload
                    )
                    .disabled(state.rateLimited)
                }
            }
            .accessibilityIdentifier("authManage.error")
        } else {
            List {
                ForEach(AuthManageController.platforms, id: \.self) { _ in
                    HStack(spacing: CouliSpacing.s3) {
                        SkeletonBlock(width: CouliComponentMetric.iconMedium, height: CouliComponentMetric.iconMedium)
                        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                            SkeletonBlock(width: CouliSpacing.s16, height: CouliSpacing.s4)
                            SkeletonBlock(height: CouliSpacing.s3)
                        }
                    }
                    .padding(.vertical, CouliSpacing.s3)
                    .listRowBackground(CouliColor.backgroundSurface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text.text("state.loading")))
            .accessibilityIdentifier("authManage.loading")
        }
    }

    private func platforms(_ state: AuthManageState) -> some View {
        List {
            if state.phase == .error {
                refreshFailure(state)
                    .listRowBackground(CouliColor.statusWarningBackground)
            } else if state.phase == .loading, state.busyPlatform == nil {
                ProgressView(text.text("state.loading"))
                    .accessibilityIdentifier("authManage.refreshing")
            }
            Section {
                ForEach(state.rows, id: \.platform) { row in
                    AuthManagePlatformView(
                        row: row, text: text, progress: progress(row.platform, state),
                        enabled: state.phase == .content && !state.rateLimited && state.busyPlatform == nil,
                        active: visible && scene == .active && !controller.revoked,
                        authorize: { controller.authorize(row.platform) }, contact: config.onContact
                    )
                    .listRowBackground(CouliColor.backgroundSurface)
                }
            } footer: {
                Text(verbatim: text.text(PurchaseKeys.authRebindNote))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("authManage.note")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable { await refresh() }
    }

    /// 系统授权窗口不一定触发场景切换。只在已提交凭证、服务端未返回时显示确认进度。
    private func progress(_ platform: String, _ state: AuthManageState) -> String? {
        if state.confirmingPlatform == platform {
            return text.text("auth.confirming")
        }
        return state.busyPlatform == platform ? text.text("state.loading") : nil
    }

    private func refreshFailure(_ state: AuthManageState) -> some View {
        let message = failureMessage(state)
        return CouliFlowLayout(horizontalSpacing: CouliSpacing.s3, verticalSpacing: CouliSpacing.s2) {
            Text(verbatim: message)
                .couliFont(.footnote)
                .foregroundColor(CouliColor.statusWarningText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("authManage.refreshFailure")
            CouliButton(text.text("state.retry"), kind: .secondary, size: .compact,
                        isEnabled: !state.rateLimited, mutedWhenDisabled: true, action: reload)
                .accessibilityIdentifier("authManage.retry")
                .couliFlowPushTrailing(.inlineOnly)
        }
        .accessibilityElement(children: .contain)
        .task(id: message) {
            if visible, scene == .active {
                CouliStatusAnnouncer.polite(message)
            }
        }
    }

    private static var now: Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func failureMessage(_ state: AuthManageState) -> String {
        let key = state.errorKey ?? AuthManageController.genericKey
        if key == AuthManageController.networkKey {
            if !state.rows.isEmpty, let lastUpdate {
                let time = CouliFormat.timeListPast(epochMillis: lastUpdate, nowEpochMillis: Self.now)
                return text.text("net.stale_data", vars: ["time": time])
            }
            return text.text("net.unavailable.desc")
        }
        if key == AuthManageController.genericKey, state.errorTraceId == nil {
            return text.text("state.load_failed.desc")
        }
        return text.withTrace(key, platform: "", traceId: state.errorTraceId)
    }

    /// 授权管理使用本页专用说明，避免出现购买或下单提示。
    private func resultMessage(_ toast: PurchaseToast) -> String {
        var key = toast.key
        switch key {
        case AuthManageController.networkKey:
            key = "state.timeout"
        case "error.30101.auth_unavailable", "error.30102.auth_unavailable", "error.30151":
            let local = key + ".auth_manage"
            if !text.text(local).isEmpty {
                key = local
            }
        default:
            break
        }
        return text.withTrace(key, platform: "", traceId: toast.traceId)
    }

    private func reload() {
        let state = controller.state
        guard visible, state.phase != .loading, state.busyPlatform == nil,
              !state.rateLimited, !controller.revoked else { return }
        controller.load()
    }

    private func refresh() async {
        guard controller.state.phase != .loading else { return }
        reload()
        for await phase in controller.$state.map(\.phase).values {
            if phase != .loading || Task.isCancelled {
                return
            }
        }
    }
}
