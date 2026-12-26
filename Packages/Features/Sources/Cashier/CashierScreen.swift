import CashierCore
import CouliNetwork
import DesignSystem
import Generated
import SwiftUI

/// PayCashier / PayConfirming / PayFailed / PayClosed / PaySuccess。只有经业务登记的原生页面才能持有控制器。
public struct CashierScreen: View {
    @ObservedObject var controller: CashierController
    @ObservedObject var gate: RetryAfterGate
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) var dismiss
    @State private var confirmingCancel = false
    let copy: CashierCopy

    public init(controller: CashierController, copy: CashierCopy) {
        self.controller = controller
        gate = controller.gate
        self.copy = copy
    }

    var state: CashierState {
        controller.state
    }

    var selecting: Bool {
        state.stage.allowsCreate || state.stage == .switching || state.stage == .creating
    }

    func text(_ key: String) -> String {
        copy.format(key, quote: controller.quote, state: state)
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: CouliSpacing.s4) {
                if selecting {
                    if state.stage == .retryable {
                        notice(title: text("incomplete"), detail: text("try_again"), warning: true)
                    }
                    price
                    methods
                    if state.stage == .busy {
                        notice(title: text("busy"), detail: text("try_other"), warning: true)
                    }
                } else {
                    result
                }
                if gate.blocked {
                    note(text("limited"))
                }
                actions
            }
            .padding(CouliSpacing.s4)
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .navigationTitle(Text(verbatim: text(selecting ? "title" : "result")))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarColorScheme(scheme, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(verbatim: text(selecting ? "title" : "result"))
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .privacySensitive()
        .alert(Text(verbatim: text("switch_title")), isPresented: switching) {
            Button(role: .cancel, action: controller.keepChannel) { Text(verbatim: text("keep")) }
            Button(action: controller.confirmSwitch) { Text(verbatim: text("change")) }
        } message: { Text(verbatim: text("switch_detail")) }
        .alert(Text(verbatim: text("cancel_title")), isPresented: $confirmingCancel) {
            Button(role: .cancel, action: {}, label: { Text(verbatim: text("back")) })
            Button(role: .destructive, action: controller.cancelOrder) { Text(verbatim: text("cancel")) }
        } message: { Text(verbatim: text("cancel_detail")) }
        .onAppear { controller.foreground(phase == .active) }
        .onChange(of: phase) { controller.foreground($0 == .active) }
        .onDisappear { controller.close() }
    }

    private var switching: Binding<Bool> {
        Binding(get: { state.stage == .switching }, set: { visible in
            if !visible {
                Task { @MainActor in controller.keepChannel() }
            }
        })
    }

    private var price: some View {
        VStack(spacing: CouliSpacing.s2) {
            note(text("required"))
            Text(verbatim: CouliFormat.money(fen: controller.quote.amountFen))
                .couliFont(.display, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .accessibilityLabel(Text(verbatim: CouliFormat.moneySpoken(fen: controller.quote.amountFen)))
            Text(verbatim: controller.quote.title)
                .couliFont(.body).foregroundColor(CouliColor.textPrimary)
            note(text("deadline"))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(CouliSpacing.s4)
        .couliCard()
    }

    private var methods: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Text(verbatim: text("method"))
                .couliFont(.title, weight: .couliSemibold)
                .accessibilityAddTraits(.isHeader)
            ForEach(state.channels, id: \.self) { channel in
                method(channel)
                Divider()
            }
            note(text("balance"))
            note(text("available"))
        }
        .foregroundColor(CouliColor.textPrimary)
        .padding(CouliSpacing.s4)
        .couliCard()
    }

    private func method(_ channel: PayChannel) -> some View {
        let selected = state.selection == channel
        return Button {
            controller.choose(channel)
        } label: {
            HStack(spacing: CouliSpacing.s3) {
                Text(verbatim: copy.channel(channel)).couliFont(.body)
                Spacer(minLength: 0)
                if selected {
                    CouliIconView(.check).foregroundColor(CouliColor.brandEmphasis)
                        .accessibilityHidden(true)
                }
            }
            .couliHitTarget()
            .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("cashier.method." + channel.rawValue)
        .disabled(!state.stage.allowsCreate || gate.blocked)
    }

    func note(_ message: String) -> some View {
        Text(verbatim: message)
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    func notice(title: String, detail: String, warning: Bool = false) -> some View {
        VStack(spacing: CouliSpacing.s2) {
            Text(verbatim: title)
                .couliFont(.heading, weight: .couliSemibold)
                .foregroundColor(warning ? CouliColor.statusWarningText : CouliColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            note(detail)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(CouliSpacing.s4)
        .couliCard()
    }

    @ViewBuilder private var actions: some View {
        if selecting {
            CouliButton(text(state.stage == .busy || state.stage == .retryable ? "retry" : "confirm"),
                        isLoading: state.stage == .creating, isEnabled: !gate.blocked && state.stage.allowsCreate,
                        fillsWidth: true, action: controller.confirm)
                .accessibilityIdentifier("cashier.submit")
        } else {
            resultActions
        }
        if state.canCancel {
            CouliButton(text("cancel"), kind: .text, isEnabled: !gate.blocked) { confirmingCancel = true }
                .accessibilityIdentifier("cashier.cancel")
        }
    }
}
