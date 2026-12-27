import CouliNetwork
import DesignSystem
import MeCore
import SwiftUI

/// 设置页的按钮回调（渲染时一次取出：执行器与版本是不可变的普通值，APP-09 共性第 4、63 条）。
@MainActor
public struct SettingsActions {
    public let row: (SettingsRow) -> Void
    public let agreement: (SettingsChoice, Int) -> Void
    public let closeSheet: (Int) -> Void
    public let askLogout: () -> Void
    public let confirmLogout: (MeDialog) -> Void
    public let confirmClear: (MeDialog) -> Void
    public let cancelDialog: (MeDialog) -> Void
    public let login: () -> Void
    public let enableFull: () -> Void
    public let retryMe: () -> Void
    public let closeSub: () -> Void
    /// 剪贴板开关（FU-X-CLIP-DEFAULT-ON C8）：捕获渲染时的执行器与版本。
    public let clipboardAuto: (Bool) -> Void

    public static func make(_ controller: SettingsController, _ state: SettingsState) -> SettingsActions {
        let version = state.version
        return SettingsActions(
            row: { [weak controller] row in controller?.onRow(row, version: version) },
            agreement: { [weak controller] choice, sheet in controller?.openAgreement(
                choice,
                version: version,
                sheet: sheet
            ) },
            closeSheet: { [weak controller] sheet in controller?.closeSheet(sheet) },
            askLogout: { [weak controller] in controller?.askLogout(version: version) },
            confirmLogout: { [weak controller] dialog in controller?.confirmLogout(dialog, version: version) },
            confirmClear: { [weak controller] dialog in controller?.confirmClear(dialog, version: version) },
            cancelDialog: { [weak controller] dialog in controller?.closeDialog(dialog) },
            login: { [weak controller] in controller?.openLogin(version: version) },
            enableFull: { [weak controller] in controller?.enableFull(version: version) },
            retryMe: { [weak controller] in controller?.retryMe() },
            closeSub: { [weak controller] in controller?.closeSub() },
            clipboardAuto: { [weak controller] on in controller?.clipboardAuto(on, version: version) }
        )
    }
}

/// 设置（Settings 路由；设计稿
/// Settings、SettingsGuest、SettingsAgreementSheet、SettingsClearCache、SettingsCacheCleared、SettingsLogoutConfirm；
/// 基本模式五项）。修改昵称、通知设置是页内子页（G32）：沿用设置路由的身份，系统返回先关闭子页。身份变了 App 换上新执行器，整页按新身份重建
/// （旧确认框、半屏、子页随旧执行器消失）。
public struct SettingsScreen: View {
    @ObservedObject var host: MePageHost<SettingsController>

    public init(host: MePageHost<SettingsController>) {
        self.host = host
    }

    public var body: some View {
        SettingsBody(controller: host.controller, repo: host.controller.deps.repo,
                     withdraw: host.controller.deps.withdraw, appear: host.onAppear)
            .id(host.serial)
    }
}

struct SettingsBody: View {
    @ObservedObject var controller: SettingsController
    @ObservedObject var repo: MeRepository
    @ObservedObject var withdraw: MeWithdrawState
    let appear: () -> Void
    @State private var childVisible = false
    @AccessibilityFocusState private var logoutFocused: Bool
    @AccessibilityFocusState private var clearFocused: Bool
    @AccessibilityFocusState private var agreementFocused: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var texts: MeTexts {
        controller.deps.texts
    }

    var body: some View {
        let state = controller.state
        let actions = SettingsActions.make(controller, state)
        let nickname = controller.nickname
        let notify = controller.notify
        ZStack {
            if state.sub == .phoneChange, let phoneChange = controller.phoneChange {
                // 换号的第 2 步必须先回第 1 步，两步共用一个设置路由。
                PhoneChangeView(controller: phoneChange)
                    .meNavigation(texts.text("phone_change.title"))
                    .meSubpageBack(texts.text("me.back"), action: actions.closeSub)
            } else {
                main(state, actions)
                    .meNavigation(texts.text("settings.title"))
                    .navigationBarBackButtonHidden(state.dialog != nil)
            }
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        // 子页关闭时控制器已经刷新资料或写入新昵称。只在设置重新可见后消费成功提示。
        .meToast(childVisible ? nil : state.toast, texts: texts) { controller.consumeToast($0) }
        .onAppear {
            if childVisible {
                childVisible = false
            } else {
                appear()
            }
        }
        .navigationDestination(isPresented: subpage(
            nickname,
            active: state.sub == .nickname,
            close: controller.close(nickname:)
        )) {
            if let nickname {
                NicknameView(controller: nickname, gate: nickname.gate)
                    .meNavigation(texts.text("nickname.title"))
                    .background(CouliColor.backgroundCanvas.ignoresSafeArea())
                    .environment(\.dynamicTypeSize, textSize)
                    .onAppear { childVisible = true }
            }
        }
        .navigationDestination(isPresented: subpage(
            notify,
            active: state.sub == .notify,
            close: controller.close(notify:)
        )) {
            if let notify {
                NotifySettingsView(controller: notify, gate: notify.gate)
                    .meNavigation(texts.text("notify.title"))
                    .background(CouliColor.backgroundCanvas.ignoresSafeArea())
                    .environment(\.dynamicTypeSize, textSize)
                    .onAppear { childVisible = true }
            }
        }
    }

    /// G32 用同一路由内的系统导航。返回和侧滑只关闭打开时的子页，迟到的回写不会关掉新子页。
    private func subpage<Page>(_ page: Page?, active: Bool, close: @escaping (Page) -> Void) -> Binding<Bool> {
        Binding(get: { active && page != nil }, set: { presented in
            if !presented, active, let page {
                close(page)
            }
        })
    }

    private func main(_ state: SettingsState, _ actions: SettingsActions) -> some View {
        list(controller.model(), actions)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.page")
            .allowsHitTesting(state.sheet == nil)
            .accessibilityHidden(state.sheet != nil)
            .sheet(
                item: agreementBinding(state, actions),
                onDismiss: { agreementFocused = true },
                content: { agreementSheet($0.id, $0.actions) }
            )
            .couliDialog(isPresented: state.dialog?.kind == SettingsState.logoutDialog,
                         restoreFocusTo: $logoutFocused) {
                logoutDialog(state.dialog ?? MeDialog(kind: "", id: 0), actions)
            }
            .couliDialog(isPresented: state.dialog?.kind == SettingsState.clearDialog, restoreFocusTo: $clearFocused) {
                clearDialog(state.dialog ?? MeDialog(kind: "", id: 0), actions)
            }
            .disabled(withdraw.busy)
    }

    private func list(_ model: SettingsModel, _ actions: SettingsActions) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s5) {
                if controller.identity.member {
                    accountNotice(actions)
                }
                ForEach(Array(model.groups.enumerated()), id: \.offset) { _, group in
                    groupView(group, actions)
                }
                footer(model.footer, actions)
            }
            .padding(.top, CouliSpacing.s2)
            .padding([.horizontal, .bottom], CouliSpacing.s4)
            .meContentWidth()
        }
    }

    private func groupView(_ group: SettingsGroup, _ actions: SettingsActions) -> some View {
        let key = MeDraftTexts.settingsKey(group.name)
        let probe = key ?? "settings.group.main"
        return MeGroup(title: key.map(texts.text), style: .settings, probe: probe) {
            ForEach(Array(group.rows.enumerated()), id: \.offset) { index, row in
                if index > 0 {
                    SettingsDivider(probe: "\(probe).divider.\(index - 1)")
                }
                settingsRow(row, actions)
            }
        }
    }

    private func logoutDialog(_ dialog: MeDialog, _ actions: SettingsActions) -> CouliDialog {
        CouliDialog(
            title: texts.text("settings.logout.confirm"), centeredTitle: true, probeID: "settings.dialog.logout",
            primary: CouliDialogAction(texts.text("settings.logout.confirm_ok")) { actions.confirmLogout(dialog) },
            secondary: CouliDialogAction(texts.text("settings.logout.confirm_cancel")) { actions.cancelDialog(dialog) }
        )
    }

    private func clearDialog(_ dialog: MeDialog, _ actions: SettingsActions) -> CouliDialog {
        CouliDialog(
            title: texts.text("settings.clear_cache"), message: texts.text("settings.clear_cache.confirm"),
            centeredTitle: true, probeID: "settings.dialog.clear",
            primary: CouliDialogAction(texts.text("settings.clear_cache.confirm_ok")) { actions.confirmClear(dialog) },
            secondary: CouliDialogAction(texts.text("settings.clear_cache.confirm_cancel")) {
                actions.cancelDialog(dialog)
            }
        )
    }

    /// 已登录时账号资料（昵称、手机号行）的读取提示与【重试】（R1-05）：没有快照时的加载失败、已有快照时本页刷新失败都呈现（统一错误文案 +
    /// trace6）；【重试】按执行器发布的读取闸门状态置灰（R1-06：禁用期开始、结束都重绘），执行层另拦。
    @ViewBuilder
    private func accountNotice(_ actions: SettingsActions) -> some View {
        if let notice = controller.accountNotice(repo.state) {
            MeNoticeBar(
                text: notice.message(texts), noticeId: notice.notice.id, retryTitle: texts.text("me.retry"),
                retryEnabled: !controller.readBlocked, retry: actions.retryMe,
                identifier: notice.refreshFailed ? "settings.meRefreshError" : "settings.meError"
            )
        }
    }

    @ViewBuilder
    private func settingsRow(_ row: SettingsRow, _ actions: SettingsActions) -> some View {
        let key = MeDraftTexts.settingsKey(row.id) ?? ""
        let identifier = "settings.row." + key.replacingOccurrences(of: "settings.", with: "")
            .replacingOccurrences(of: "me.grid.", with: "")
        let title = texts.text(key)
        let me = repo.me(of: controller.identity)
        switch row.id {
        case SettingsItems.idNickname:
            MeRow(title: title, value: me?.nickname ?? "", clickable: row.clickable, identifier: identifier,
                  style: .settings, probe: identifier) {
                actions.row(row)
            }
        case SettingsItems.idPhone:
            let value = me.map { texts.text($0.phoneBound ? "settings.phone.bound" : "settings.phone.unbound") } ?? ""
            MeRow(title: title, value: value, clickable: row.clickable, identifier: identifier, style: .settings,
                  probe: identifier) { actions.row(row) }
        case SettingsItems.idClearCache:
            let size = controller.state.cacheBytes.map(CacheSize.text) ?? texts.text("settings.clear_cache.unknown")
            MeRow(title: title, value: size, identifier: identifier, style: .settings, probe: identifier) {
                actions.row(row)
            }
            .accessibilityFocused($clearFocused)
        case SettingsItems.idAgreement:
            MeRow(title: title, identifier: identifier, style: .settings, probe: identifier) { actions.row(row) }
                .accessibilityFocused($agreementFocused)
        case SettingsItems.idClipboard:
            // 默认开启、品牌色轨道（MeSwitchRow），切换直接生效、不出弹层（BR-ID-16 2026-10-30）
            MeSwitchRow(
                title: title, subtitle: texts.text(key + ".desc"), isOn: controller.clipboardAutoOn, texts: texts,
                identifier: identifier, style: .settings, probe: identifier, controlProbe: identifier + ".switch",
                onChange: actions.clipboardAuto
            )
        case SettingsItems.idResetTip:
            // R1-06：按 resetTip 闸门置灰（执行器发布禁用期开始 / 结束），执行层另拦；动作行不画箭头（BR-ATTR-21）
            MeRow(
                title: title, clickable: row.clickable, enabled: !controller.resetTipBlocked, identifier: identifier,
                style: .settings, showsChevron: false, probe: identifier
            ) { actions.row(row) }
        default:
            MeRow(title: title, clickable: row.clickable, identifier: identifier, style: .settings,
                  probe: identifier) { actions.row(row) }
        }
    }

    @ViewBuilder
    private func footer(_ footer: String, _ actions: SettingsActions) -> some View {
        switch footer {
        case SettingsItems.footerEnableFull:
            basicFooter(actions)
        case SettingsItems.footerLogin:
            guestFooter(actions)
        default:
            CouliButton(
                texts.text("settings.logout"), kind: .secondary, isLoading: controller.state.busy, fillsWidth: true,
                labelProbeID: "settings.logout.label", weight: .couliMedium, action: actions.askLogout
            )
            .meProbe("settings.logout.button", role: "button")
            .accessibilityFocused($logoutFocused)
            .accessibilityIdentifier("settings.logout")
        }
    }

    /// 基本模式：提示条 + 通栏主按钮（G-S08 ④；提示条是静态文字，不新增动作）。
    private func basicFooter(_ actions: SettingsActions) -> some View {
        VStack(spacing: CouliSpacing.s5) {
            SettingsNoticeBar(
                icon: .info, iconColor: CouliColor.textSecondary, background: CouliColor.backgroundMuted,
                probe: "settings.basic.notice"
            ) {
                MeText(texts.text("privacy.basic_mode.notice"), style: .footnote, weight: .couliMedium,
                       probe: "settings.basic.notice.text")
                    .foregroundColor(CouliColor.textPrimary)
            }
            .accessibilityElement(children: .combine)
            CouliButton(texts.text("privacy.basic_mode.enable"), fillsWidth: true,
                        labelProbeID: "settings.enableFull.label", action: actions.enableFull)
                .meProbe("settings.enableFull.button", role: "button")
                .accessibilityIdentifier("settings.enableFull")
        }
    }

    /// 游客：居中说明 + 文字链接（G-S08 ①；回调不变，标识挂在命中区上）。
    private func guestFooter(_ actions: SettingsActions) -> some View {
        VStack(spacing: CouliSpacing.s2) {
            Text(verbatim: texts.text("settings.guest_footer"))
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .couliTextNaturalProbe("settings.guest.text", role: "text", text: texts.text("settings.guest_footer"),
                                       style: .footnote)
                .frame(maxWidth: .infinity)
            SettingsTextLink(title: texts.text("settings.go_login"), color: CouliColor.textLink,
                             probe: "settings.guest.link", hitProbe: "settings.guest.link.hit", action: actions.login)
                .accessibilityIdentifier("settings.login")
        }
        .padding(.top, CouliSpacing.s2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.guestFooter")
    }
}

private extension SettingsBody {
    struct AgreementPresentation: Identifiable {
        let id: Int
        let actions: SettingsActions
    }

    /// 下滑、读屏返回、关闭按钮都用半屏打开时的编号。迟到的取消不能关闭新半屏或重放一次打开。
    func agreementBinding(_ state: SettingsState, _ actions: SettingsActions) -> Binding<AgreementPresentation?> {
        let current = state.sheet.map { AgreementPresentation(id: $0, actions: actions) }
        return Binding(get: { current }, set: { value in
            if value == nil, let current {
                current.actions.closeSheet(current.id)
            }
        })
    }

    func agreementSheet(_ sheet: Int, _ actions: SettingsActions) -> some View {
        let choices = SettingsItems.model(
            level: MeLevel.guest, platform: MePlatform.ios, phoneBound: nil, nicknameEditable: false,
            serviceSwitchAvailable: false, deleteAccountAvailable: false
        ).groups.flatMap(\.rows).first { $0.id == SettingsItems.idAgreement }?.choices ?? []
        return CouliSheet(
            title: texts.text("settings.agreement"), closeLabel: texts.text("me.close"),
            closeID: "settings.sheet.close", probeID: "settings.sheet", systemPresentation: true,
            onClose: { actions.closeSheet(sheet) },
            content: {
                VStack(spacing: 0) {
                    ForEach(Array(choices.enumerated()), id: \.element.type) { index, choice in
                        if index > 0 {
                            SettingsDivider(probe: "settings.agreement.divider")
                        }
                        let title = choice.type == "agreement" ? "settings.agreement.user"
                            : "settings.agreement.privacy"
                        MeRow(title: texts.text(title), identifier: "settings.agreement." + choice.type,
                              style: .settings, settingsMinHeight: CouliHitTarget.systemSheetMinimum,
                              probe: "settings.agreement." + choice.type) {
                            actions.agreement(choice, sheet)
                        }
                    }
                }
            },
            actions: { EmptyView() }
        )
        .environment(\.dynamicTypeSize, textSize)
        .accessibilityIdentifier("settings.agreementSheet")
    }
}

extension View {
    /// 页内子页的返回（关子页，不出栈）：隐藏系统返回，左上放同样的返回按钮；侧滑返回随系统返回一起被禁用（不会把整个设置页带走）。
    func meSubpageBack(_ label: String, action: @escaping () -> Void) -> some View {
        navigationBarBackButtonHidden(true)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: action) {
                        CouliIconView(.back)
                            .foregroundColor(CouliColor.textPrimary)
                            .couliHitTarget()
                    }
                    .accessibilityLabel(Text(verbatim: label))
                    .accessibilityIdentifier("me.subpage.back")
                }
            }
    }
}
